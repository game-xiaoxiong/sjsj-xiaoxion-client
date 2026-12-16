'use strict';

// 代理子进程入口（2026-12-15 网络波动修复·第 4 点）。
//
// 背景：原来 swf-proxy 跑在 Electron 主进程里，6 个游戏窗口的实时包转发
// （HTTP 透传 + CONNECT 隧道）与 UI、日志、JSON 序列化共用同一个事件循环，
// 主进程任何一点同步开销都会让所有窗口同时网络波动。这里把整个代理搬进
// 独立子进程：主进程再忙，转发照常进行。
//
// 与主进程（proxy-host.js）的 IPC 协议（JSON over Node ipc channel）：
//   主 → 子：{ type: 'settings', public, model }  设置快照（session/agent 路由用）
//             { type: 'stop' }                    优雅退出（先落盘日志再退）
//   子 → 主：{ type: 'ready', port }              代理已监听
//             { type: 'daily', event, fields }    转发主进程 logDailyAgent
//
// 代理自身的运行日志直接写 sjsj_proxy.log（logger 异步缓冲 + O_APPEND，主/子
// 各持 fd 追加安全），不走 IPC，避免日志量占用通道。本文件连同依赖的 6 个
// 模块只用 node 内置模块（零 npm 依赖），打包进 app.asar 后由主进程
// fork（ELECTRON_RUN_AS_NODE）拉起。

const logger = require('./logger');
const swfProxy = require('./swf-proxy');

const PROXY_LOG = logger.tmpFile('sjsj_proxy.log');
// 兜底：主进程始终会先发 settings 再等 ready；这里是协议异常时的自启动时限。
const SETTINGS_GRACE_MS = 3000;

let settings = { public: {}, model: null };
let started = false;

function send(msg) {
  if (typeof process.send !== 'function') return;
  try { process.send(msg); } catch (e) { /* 通道断了就交给退出流程兜底 */ }
}

// session/agent 路由的三个供给函数：全部读「最近一次收到的设置快照」，
// 主进程 pushSettings 后下一条请求即生效（与原来同进程直调语义等价）。
swfProxy.setSessionProviders(
  function () { return settings.public; },
  function () { return settings.model; },
  function (event, fields) { send({ type: 'daily', event: event, fields: fields }); }
);

function startProxy() {
  const wantPort = parseInt(process.argv[2], 10) || 0; // 主进程重启时沿用上次端口
  swfProxy.start({
    port: wantPort,
    log: function (m) { logger.append(PROXY_LOG, m); }
  }).then(function (p) {
    send({ type: 'ready', port: p });
  }, function (e) {
    // 起不来（典型：端口被占）→ 非 0 退出，主进程按重启策略处理
    console.error('[proxy-child] start failed: ' + ((e && e.message) || e));
    process.exit(1);
  });
}

function beginStartup() {
  if (started) return;
  started = true;
  startProxy();
}

process.on('message', function (msg) {
  if (!msg || typeof msg !== 'object') return;
  if (msg.type === 'settings') {
    settings.public = msg.public || {};
    settings.model = msg.model || null;
    beginStartup(); // 收到首帧设置才开始监听，保证第一个请求就有完整配置
  } else if (msg.type === 'stop') {
    try { swfProxy.stop(); } catch (e) { /* ignore */ }
    logger.flushSync();
    process.exit(0);
  }
});

// 主进程没了（崩溃/被杀）→ 自己跟着退，别留下孤儿代理一直占着端口。
process.on('disconnect', function () {
  try { swfProxy.stop(); } catch (e) { /* ignore */ }
  logger.flushSync();
  process.exit(0);
});

process.on('uncaughtException', function (e) {
  try { logger.append(PROXY_LOG, 'CHILD-UNCAUGHT ' + ((e && e.stack) || e)); } catch (_) { /* ignore */ }
  logger.flushSync();
  process.exit(1); // 主进程会拉起新实例（同一端口）
});

process.on('unhandledRejection', function (reason) {
  try { logger.append(PROXY_LOG, 'CHILD-REJECT ' + ((reason && reason.stack) || reason)); } catch (_) { /* ignore */ }
});

// 兜底自启动（保持 ref：协议异常时子进程不能悄悄什么都不监听就退干净）。
setTimeout(beginStartup, SETTINGS_GRACE_MS);
