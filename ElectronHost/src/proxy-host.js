'use strict';

// 代理宿主（主进程侧）——2026-12-15 网络波动修复·第 4 点。
//
// 真正跑流量的 swf-proxy 服务在独立子进程（proxy-child.js）里：6 个游戏窗口
// 的 HTTP 透传 / CONNECT 隧道不再与主进程事件循环（UI、日志、JSON 序列化）
// 抢时间，主进程再卡也不拖慢游戏包转发。
//
// 本模块只做四件事：fork 子进程、等 ready、把设置快照推进去、监控重启。
// 对外 API 与原 swf-proxy 保持一致（main.js / game-window.js 无缝替换）：
//   start(opts) → Promise<port> / stop() / getPort() / setSessionProviders()
// 另有 pushSettings()：设置保存后同步最新快照（main.js settings:save 调用）。
//
// 子进程文件解析：开发态直接 fork src/proxy-child.js；打包态若构建时解包到
// app.asar.unpacked（build.ps1 --unpack-dir）则优先 fork 解包副本——子进程是
// ELECTRON_RUN_AS_NODE，读真实文件最稳；否则退回 asar 内路径（Electron 的
// asar fs 补丁同样作用于 RUN_AS_NODE 模式）。
//
// 子进程崩溃自愈：意外退出后沿用原端口重启（游戏窗口 setProxy 的配置不用
// 变，重连即恢复）；连续 3 次「没 ready 就退出」判定起不来，放弃并置端口 0。

const { fork } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

const READY_TIMEOUT_MS = 10000; // fork → ready 的最长等待
const STOP_KILL_MS = 800;       // 发 stop 后仍未退 → 强杀兜底
const RESTART_DELAY_MS = 1000;  // 意外退出后的重启间隔
const MAX_BOOT_FAILURES = 3;    // 连续「没 ready 就退出」的容忍次数

let child = null;
let port = 0;                 // 最近一次 ready 的端口；重启沿用，游戏侧代理配置不失效
let stopping = false;
let startPromise = null;
let readyWaiters = [];        // start() 的待决 {resolve, reject}
let startTimer = null;
let restartTimer = null;
let bootFailures = 0;         // 连续启动失败计数（ready 后清零）

let logFn = function () {};
let getPublic = function () { return {}; };
let getRuntimeModel = function () { return null; };
let dailyLog = function () {};

function log(msg) {
  try { logFn(String(msg)); } catch (e) { /* 日志不能影响业务 */ }
}

function childScript() {
  const p = path.join(__dirname, 'proxy-child.js');
  const unpacked = p.replace('app.asar' + path.sep, 'app.asar.unpacked' + path.sep);
  if (unpacked !== p) {
    try {
      if (fs.existsSync(unpacked)) return unpacked;
    } catch (e) { /* 回退 asar 路径 */ }
  }
  return p;
}

function snapshot() {
  let pub = {};
  let model = null;
  try { pub = getPublic() || {}; } catch (e) { /* 读设置失败给空，透传不受影响 */ }
  try { model = getRuntimeModel(); } catch (e) { /* ignore */ }
  return { type: 'settings', public: pub, model: model };
}

function pushSettings() {
  if (!child || !child.connected) return;
  try { child.send(snapshot()); } catch (e) { log('push settings failed: ' + e.message); }
}

function flushWaiters(fn) {
  const ws = readyWaiters;
  readyWaiters = [];
  for (let i = 0; i < ws.length; i++) fn(ws[i]);
}

function clearStartTimer() {
  if (startTimer !== null) { clearTimeout(startTimer); startTimer = null; }
}

function scheduleRestart() {
  if (restartTimer !== null || stopping) return;
  restartTimer = setTimeout(function () {
    restartTimer = null;
    if (stopping || child) return;
    spawnChild(port); // 沿用原端口：游戏窗口的 setProxy 配置不用变
  }, RESTART_DELAY_MS);
}

function spawnChild(wantPort) {
  const c = fork(childScript(), [String(wantPort || 0)], {
    cwd: os.tmpdir(), // cwd 不能落在 asar 虚拟目录里（electron#2708）
    env: Object.assign({}, process.env, { ELECTRON_RUN_AS_NODE: '1' }),
    stdio: ['ignore', 'pipe', 'pipe', 'ipc']
  });
  child = c;
  let ready = false;

  c.stdout.on('data', function (d) { log('[proxy-child] ' + d); });
  c.stderr.on('data', function (d) { log('[proxy-child:err] ' + d); });

  c.on('message', function (msg) {
    if (!msg || typeof msg !== 'object') return;
    if (msg.type === 'ready') {
      ready = true;
      bootFailures = 0;
      port = Number(msg.port) || 0;
      log('proxy child ready pid=' + c.pid + ' port=' + port);
      flushWaiters(function (w) { w.resolve(port); });
    } else if (msg.type === 'daily') {
      try { dailyLog(msg.event, msg.fields); } catch (e) { /* ignore */ }
    }
  });

  c.on('error', function (e) {
    log('proxy child error: ' + ((e && e.message) || e));
  });

  c.on('exit', function (code, signal) {
    if (c.__stopped || stopping) {
      log('proxy child stopped (code=' + code + ' signal=' + signal + ')');
      return;
    }
    if (child === c) child = null;
    if (!ready) {
      bootFailures++;
      flushWaiters(function (w) {
        w.reject(new Error('proxy child exited before ready (code=' + code + ' signal=' + signal + ')'));
      });
      if (bootFailures >= MAX_BOOT_FAILURES) {
        port = 0;
        log('proxy child failed to start ' + bootFailures + ' times, giving up');
        return;
      }
      log('proxy child boot failure ' + bootFailures + '/' + MAX_BOOT_FAILURES + ' (code=' + code + ')');
    } else {
      log('proxy child exited unexpectedly (code=' + code + ' signal=' + signal + '), restarting');
    }
    scheduleRestart();
  });

  // 先推设置、子进程收到后才开始监听：session/agent 路由从第一个请求起就有完整配置。
  try {
    c.send(snapshot());
  } catch (e) {
    log('send settings failed: ' + e.message);
    flushWaiters(function (w) { w.reject(e); });
  }
}

function start(opts) {
  opts = opts || {};
  if (typeof opts.log === 'function') logFn = opts.log;
  if (child) return Promise.resolve(port);
  if (startPromise) return startPromise;

  stopping = false;
  bootFailures = 0;
  startPromise = new Promise(function (resolve, reject) {
    readyWaiters.push({ resolve: resolve, reject: reject });
    startTimer = setTimeout(function () {
      startTimer = null;
      log('proxy child ready timeout after ' + READY_TIMEOUT_MS + 'ms');
      flushWaiters(function (w) { w.reject(new Error('proxy child ready timeout')); });
      const c = child;
      if (c) {
        c.__stopped = true; // 超时杀掉不算「意外退出」，不再重启（main.js catch 会 stop）
        child = null;
        try { c.kill(); } catch (e) { /* ignore */ }
      }
    }, READY_TIMEOUT_MS);
    spawnChild(0);
  }).then(
    function (p) { startPromise = null; clearStartTimer(); return p; },
    function (e) { startPromise = null; clearStartTimer(); throw e; }
  );
  return startPromise;
}

function stop() {
  stopping = true;
  if (restartTimer !== null) { clearTimeout(restartTimer); restartTimer = null; }
  clearStartTimer();
  flushWaiters(function (w) { w.reject(new Error('proxy host stopped')); });
  const c = child;
  child = null;
  port = 0;
  if (!c) return;
  c.__stopped = true;
  log('proxy host stop (pid=' + c.pid + ')');
  try { if (c.connected) c.send({ type: 'stop' }); } catch (e) { /* ignore */ }
  const t = setTimeout(function () {
    try { c.kill(); } catch (e) { /* ignore */ }
  }, STOP_KILL_MS);
  if (t.unref) t.unref(); // 不要因为这个兜底定时器拖住退出
}

module.exports = {
  start: start,
  stop: stop,
  getPort: function () { return port; },
  setSessionProviders: function (settingsProvider, modelProvider, logProvider) {
    if (typeof settingsProvider === 'function') getPublic = settingsProvider;
    if (typeof modelProvider === 'function') getRuntimeModel = modelProvider;
    if (typeof logProvider === 'function') dailyLog = logProvider;
    pushSettings(); // 若已在跑，立刻同步最新快照
  },
  pushSettings: pushSettings,
  getStats: function () { return { port: port, pid: child ? child.pid : 0, running: !!child }; }
};
