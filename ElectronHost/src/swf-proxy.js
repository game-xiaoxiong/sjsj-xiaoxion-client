'use strict';

// 本地资源代理：游戏 session 经 session.setProxy() 指到这里。
// 2026-12-15 起本模块由 proxy-child.js 在独立子进程内启动（主进程只做
// fork/监控/设置推送，见 proxy-host.js）——本文件自身不感知进程边界。
// 动态资源缓冲已于 2026-11-08 移除，SWF 一律回源：
//   - 一切请求（SWF/登录接口/动态资源/html/js）→ 原样透传到源站；
//   - https CONNECT → 隧道直通；flash.cn（Flash 中心更新/EOL 域）拦截并记录；
//   - /www_sjsj/myt/hook.swf → 本地 hook 注入（F3 日常任务 / F7 属性面板）；
//   - game.html → 改写主 SWF embed 指向本地 hook.swf。
//
// 透传部分沿用 mac 分支 cache-proxy.js 的连接策略：网络抖动有限次重试、
// 源站并发闸门（避免登录高峰把源站打超时）、未发送任何字节前才允许重试。

const http = require('http');
const net = require('net');
const fs = require('fs');
const os = require('os');
const path = require('path');
const zlib = require('zlib');
const pkAI = require('./pk-ai-bridge');
const gameSession = require('./game-session-bridge');

const TIMEOUT_MS = 10000;
// 2026-11-29 卡顿优化：失败上报不再反复重试占用并发闸门。
const ATTEMPTS = 2;
const RETRY_DELAYS = [250];
const MAX_CONCURRENT = 8;

const HOP_HEADERS = new Set([
  'connection', 'keep-alive', 'proxy-authenticate', 'proxy-authorization',
  'proxy-connection', 'te', 'trailer', 'transfer-encoding', 'upgrade'
]);

let server = null;
let port = 0;
let logFn = function () {};
let sessionSettingsProvider = function () {
  return { agents: { pk: true, quiz: true, dungeon: true }, model: null };
};
let sessionModelProvider = function () { return null; };
let dailyAgentLog = function () {};

const stats = { pass: 0, err: 0, htmlRewrite: 0, hookHit: 0, hookMiss: 0, swfHit: 0, swfMerged: 0, swfMiss: 0 };

const HOOK_PATH = '/www_sjsj/myt/hook.swf';
const HOOK_FILE = path.join(__dirname, 'hook', 'dist', 'hook.swf');
const PATHFIND_PATH = '/www_sjsj/myt/pathfind.json';
const PATHFIND_FILE = path.join(__dirname, 'hook', 'dist', 'pathfind.json');
const HOOKLOG_PATH = '/www_sjsj/myt/hook-log';
const GAME_HTML_RE = /\/game\.html$/i;
const EMBED_RE = /resVersion\s*\+\s*"\/Loading_[^"]+\.swf"/;

function hookFile() {
  if (process.env.MYT_HOOK === '0') return null;
  // 外部覆盖：打包版(app.asar)内 hook.swf 是打包时的旧版本，测试期间可让
  // MYT_HOOK_FILE 指向新编译的 src/hook/dist/hook.swf，免重新打包。
  if (process.env.MYT_HOOK_FILE) {
    try {
      return fs.statSync(process.env.MYT_HOOK_FILE).isFile() ? process.env.MYT_HOOK_FILE : null;
    } catch (e) {
      return null;
    }
  }
  try {
    return fs.statSync(HOOK_FILE).isFile() ? HOOK_FILE : null;
  } catch (e) {
    return null;
  }
}

function rewriteGameHtml(html) {
  if (!EMBED_RE.test(html)) return null;
  return html.replace(EMBED_RE, '"myt/hook.swf"');
}

function log(msg) {
  try { logFn(msg); } catch (e) { /* ignore */ }
}

// 非 4399 域的请求逐条记录（插件的 Flash 更新/EOL 检查会以这种形式暴露）
const QUIET_HOST = /(^|\.)(4399\.com|wanwan4399\.com)$/i;
// flash.cn = 重橙 Flash 中心（更新/EOL 弹窗判定链）：拦截用于抑制「升级 Flash 大厅版」弹窗
const FLASHCN_HOST = /(^|\.)flash\.cn$/i;

function norm(v) {
  return String(v || '').trim().replace(/^W\//, '');
}

function etagMatches(clientVal, storedVal) {
  if (!clientVal || !storedVal) return false;
  return String(clientVal).split(',').some(function (t) {
    return norm(t) === norm(storedVal) || t.trim() === '*';
  });
}

function filterHeaders(headers) {
  const out = {};
  Object.keys(headers || {}).forEach(function (k) {
    const lk = k.toLowerCase();
    if (HOP_HEADERS.has(lk) || lk === 'content-length') return;
    out[lk] = headers[k];
  });
  return out;
}

function forwardHeaders(req) {
  const out = {};
  Object.keys(req.headers || {}).forEach(function (k) {
    const lk = k.toLowerCase();
    if (HOP_HEADERS.has(lk)) return;
    out[lk] = req.headers[k];
  });
  return out;
}

// --- 源站透传（带重试 + 并发闸门） ------------------------------------------

let active = 0;
const queue = [];

function acquire() {
  return new Promise(function (resolve) {
    if (active < MAX_CONCURRENT) { active++; resolve(); }
    else queue.push(resolve);
  });
}

function release() {
  const next = queue.shift();
  if (next) next();
  else active--;
}

function delay(ms) {
  return new Promise(function (resolve) { setTimeout(resolve, ms); });
}

// 源站 keep-alive Agent：复用 TCP 连接，多开高并发时避免每请求重新握手/慢启动。
// maxSockets 与全局并发闸门一致，避免 agent 内部再排队。
const ORIGIN_AGENT = new http.Agent({
  keepAlive: true,
  maxSockets: MAX_CONCURRENT,
  maxFreeSockets: MAX_CONCURRENT,
  timeout: TIMEOUT_MS + 5000
});

function forwardOnce(target, method, headers, body) {
  return new Promise(function (resolve, reject) {
    let u;
    try { u = new URL(target); } catch (e) { return reject(e); }
    const opts = {
      hostname: u.hostname,
      port: u.port || 80,
      path: u.pathname + u.search,
      method: method,
      headers: headers,
      agent: ORIGIN_AGENT
    };
    const req = http.request(opts, function (res) { resolve(res); });
    req.setTimeout(TIMEOUT_MS, function () {
      // keep-alive 复用连接时 socket 已是连接态；用 socket.connecting 区分「连不上」与「连上后停顿」
      const connecting = req.socket ? req.socket.connecting : true;
      const err = new Error(connecting ? 'connect timeout' : 'origin timeout');
      err.code = connecting ? 'ECONNECTTIMEOUT' : 'ESTALL';
      req.destroy(err);
    });
    req.on('error', reject);
    if (body) req.write(body);
    req.end();
  });
}

// 连接阶段的致命错误（连不上/拒绝/超时）重试注定还是失败，
// 白占并发闸门 30+ 秒，会让游戏同时刻的其它请求被拖慢 → 直接快速失败。
const FATAL_CONNECT_CODES = new Set([
  'ETIMEDOUT', 'ECONNECTTIMEOUT', 'ECONNREFUSED', 'EHOSTUNREACH', 'ENETUNREACH', 'EADDRNOTAVAIL',
  // 连上后卡住：重试通常同样卡住，却会白占闸门约 10 秒 → 直接快速失败。
  'ESTALL'
]);

async function forwardWithRetry(target, req, body) {
  let lastErr = null;
  for (let i = 0; i < ATTEMPTS; i++) {
    if (i > 0) await delay(RETRY_DELAYS[i - 1]);
    try {
      return await forwardOnce(target, req.method, forwardHeaders(req), body);
    } catch (e) {
      lastErr = e;
      if (e && FATAL_CONNECT_CODES.has(e.code)) {
        log('fatal ' + target + ' (' + e.code + '): ' + e.message);
        break;
      }
      log('retry ' + target + ' (' + (i + 1) + '/' + ATTEMPTS + '): ' + e.message);
    }
  }
  throw lastErr;
}

// 未向客户端写过任何字节时才允许重试；POST 等有 body 的请求先整体读入内存。
function passthrough(req, res, target, body) {
  stats.pass++;
  (async function () {
    await acquire();
    try {
      const pres = await forwardWithRetry(target, req, body);
      const h = filterHeaders(pres.headers);
      if (pres.headers['content-length']) h['content-length'] = pres.headers['content-length'];
      res.writeHead(pres.statusCode, h);
      pres.pipe(res);
    } catch (e) {
      stats.err++;
      log('PASS-ERR ' + target + ' ' + e.message);
      try { res.writeHead(502); res.end(); } catch (e2) { /* ignore */ }
    } finally {
      release();
    }
  })();
}

function handlePassthrough(req, res, target) {
  if (req.method !== 'GET' && req.method !== 'HEAD') {
    const chunks = [];
    req.on('data', function (c) { chunks.push(c); });
    req.on('end', function () { passthrough(req, res, target, Buffer.concat(chunks)); });
    req.on('error', function () { passthrough(req, res, target, null); });
    return;
  }
  passthrough(req, res, target, null);
}

// --- SWF 静态资源：内存缓存 + 请求合并（多开去重，不落盘） --------------------
// 同版本 SWF（main.swf / sj_include.swf 等大文件）多开时 N 个窗口重复请求同一 URL，
// 这里缓存响应 + 合并并发请求，只回源一次，其余窗口命中内存缓存。
// 仅缓存 GET/HEAD 的 .swf；不区分 Cookie（SWF 为公开静态资源，内容与账号无关）。

const SWF_CACHE_MAX_ENTRIES = 200;
const SWF_CACHE_MAX_BYTES = 64 * 1024 * 1024;
const swfCache = new Map();    // url -> { status, headers, body, at }
const swfInflight = new Map(); // url -> Promise<entry>
let swfCacheBytes = 0;

function isSwfUrl(p) {
  return /\.swf$/i.test(String(p || '').split('?')[0]);
}

function swfCacheGet(url) {
  const hit = swfCache.get(url);
  if (!hit) return null;
  // LRU：访问过就移到末尾
  swfCache.delete(url);
  swfCache.set(url, hit);
  return hit;
}

function swfCachePut(url, entry) {
  if (swfCache.has(url)) {
    const old = swfCache.get(url);
    swfCacheBytes -= old.body ? old.body.length : 0;
    swfCache.delete(url);
  }
  swfCache.set(url, entry);
  swfCacheBytes += entry.body ? entry.body.length : 0;
  // 超出上限 → 淘汰最久未用
  while (swfCache.size > SWF_CACHE_MAX_ENTRIES || swfCacheBytes > SWF_CACHE_MAX_BYTES) {
    const oldest = swfCache.keys().next().value;
    if (oldest === undefined) break;
    const old = swfCache.get(oldest);
    swfCacheBytes -= old.body ? old.body.length : 0;
    swfCache.delete(oldest);
  }
}

function serveCachedSwf(entry, req, res) {
  if (entry.headers.etag && etagMatches(req.headers['if-none-match'], entry.headers.etag)) {
    const h304 = { etag: entry.headers.etag };
    if (entry.headers['last-modified']) h304['last-modified'] = entry.headers['last-modified'];
    res.writeHead(304, h304);
    res.end();
    return;
  }
  const h = Object.assign({}, entry.headers);
  h['content-length'] = entry.body.length;
  res.writeHead(entry.status, h);
  if (req.method === 'HEAD') res.end();
  else res.end(entry.body);
}

// 回源一次并缓存；带重试 + 并发闸门（与透传一致）
function fetchAndCacheSwf(target, req) {
  return new Promise(function (resolve, reject) {
    (async function () {
      await acquire();
      try {
        const pres = await forwardWithRetry(target, req, null);
        const chunks = [];
        await new Promise(function (res2, rej2) {
          pres.on('data', function (c) { chunks.push(c); });
          pres.on('end', res2);
          pres.on('error', rej2);
        });
        const body = Buffer.concat(chunks);
        const headers = filterHeaders(pres.headers);
        if (pres.headers['content-length']) headers['content-length'] = pres.headers['content-length'];
        const entry = { status: pres.statusCode, headers: headers, body: body, at: Date.now() };
        if (pres.statusCode === 200 && body.length) {
          swfCachePut(target, entry);
        } else if (pres.statusCode !== 200) {
          stats.swfMiss = (stats.swfMiss || 0) + 1;
        }
        resolve(entry);
      } catch (e) {
        stats.err++;
        log('SWF-FETCH-ERR ' + target + ' ' + e.message);
        reject(e);
      } finally {
        release();
      }
    })();
  });
}

function handleSwfCached(req, res, target) {
  if (req.method !== 'GET' && req.method !== 'HEAD') {
    handlePassthrough(req, res, target);
    return;
  }
  const hit = swfCacheGet(target);
  if (hit) {
    stats.swfHit = (stats.swfHit || 0) + 1;
    serveCachedSwf(hit, req, res);
    return;
  }
  let p = swfInflight.get(target);
  if (p) {
    stats.swfMerged = (stats.swfMerged || 0) + 1;
  } else {
    p = fetchAndCacheSwf(target, req);
    swfInflight.set(target, p);
    p.then(
      function () { swfInflight.delete(target); },
      function () { swfInflight.delete(target); }
    );
  }
  p.then(function (entry) {
    serveCachedSwf(entry, req, res);
  }, function () {
    try { res.writeHead(502); res.end(); } catch (e) { /* ignore */ }
  });
}

// --- 本地 hook SWF（F7 属性面板） ---------------------------------------------

let hookCache = { mtimeMs: 0, body: null };

function handleHook(req, res) {
  const file = hookFile();
  if (!file) {
    stats.hookMiss++;
    res.writeHead(404, { 'content-type': 'text/plain', 'cache-control': 'no-store' });
    res.end('hook not built');
    return;
  }
  try {
    const st = fs.statSync(file);
    if (!hookCache.body || st.mtimeMs !== hookCache.mtimeMs) {
      hookCache = { mtimeMs: st.mtimeMs, body: fs.readFileSync(file) };
    }
    stats.hookHit++;
    res.writeHead(200, {
      'content-type': 'application/x-shockwave-flash',
      'content-length': hookCache.body.length,
      'cache-control': 'no-cache'
    });
    if (req.method === 'HEAD') res.end();
    else res.end(hookCache.body);
  } catch (e) {
    stats.err++;
    log('HOOK ERR ' + e.message);
    try { res.writeHead(500); res.end(); } catch (e2) { /* ignore */ }
  }
}

// 寻路配置：Hook 每次切图(793)拉取一次；mtime 缓存，改完 JSON 下一张图直接生效（不用重启）
let pfCache = { mtimeMs: 0, body: null };
function handlePathfind(req, res) {
  try {
    const st = fs.statSync(PATHFIND_FILE);
    if (!pfCache.body || st.mtimeMs !== pfCache.mtimeMs) {
      pfCache = { mtimeMs: st.mtimeMs, body: fs.readFileSync(PATHFIND_FILE) };
    }
    res.writeHead(200, {
      'content-type': 'application/json; charset=utf-8',
      'content-length': pfCache.body.length,
      'cache-control': 'no-cache'
    });
    if (req.method === 'HEAD') res.end();
    else res.end(pfCache.body);
  } catch (e) {
    res.writeHead(404, { 'content-type': 'application/json', 'cache-control': 'no-cache' });
    res.end('{"default":{},"maps":{}}');
  }
}

// 神秘商人测试日志：Flash POST /www_sjsj/myt/hook-log → 追加写 src/hook/dist/hook-log-<port>.txt
// （与 test-farm.js / test-lddebug.js 读取的 hook-log-<proxyPort>.txt 约定一致）
// hook-log 落盘位置：开发树写 src/hook/dist/hook-log-<port>.txt（test-farm 读取）；
// 打包版(app.asar)内不可写，回退 %TEMP%/maiyatang-hook-log-<port>.txt。
let hookLogPath = '';
function resolveHookLogPath() {
  if (String(__dirname).indexOf('app.asar') >= 0) {
    hookLogPath = path.join(os.tmpdir(), 'maiyatang-hook-log-' + port + '.txt');
  } else {
    hookLogPath = path.join(__dirname, 'hook', 'dist', 'hook-log-' + port + '.txt');
  }
  return hookLogPath;
}

// 2026-11-29 卡顿优化：hook-log 改为批量异步写。
// 原实现每条 POST 在主进程做两次 appendFileSync，多开时 netcap 高频 POST
// 会同步阻塞事件循环，拖慢所有窗口的代理转发。
let _hookLogPending = [];
let _hookLogFlushTimer = 0;

function hookLogTargets() {
  if (!hookLogPath) resolveHookLogPath();
  // 固定名（用户排查用）：src/hook/dist/hook-log.txt，打包版回退 %TEMP%/maiyatang-hook-log.txt
  const fixedPath = String(__dirname).indexOf('app.asar') >= 0
    ? path.join(os.tmpdir(), 'maiyatang-hook-log.txt')
    : path.join(__dirname, 'hook', 'dist', 'hook-log.txt');
  return [hookLogPath, fixedPath];
}

function flushHookLog() {
  _hookLogFlushTimer = 0;
  if (!_hookLogPending.length) return;
  const batch = Buffer.concat(_hookLogPending);
  _hookLogPending = [];
  for (const target of hookLogTargets()) {
    fs.appendFile(target, batch, function (err) {
      if (err) log('HOOKLOG ERR ' + target + ' ' + err.message);
    });
  }
}

function queueHookLog(data) {
  _hookLogPending.push(data);
  if (!_hookLogFlushTimer) _hookLogFlushTimer = setTimeout(flushHookLog, 50);
}

function handleHookLog(req, res) {
  if (req.method !== 'POST') {
    res.writeHead(405, { 'content-type': 'text/plain', 'cache-control': 'no-store' });
    res.end('POST only');
    return;
  }
  const chunks = [];
  let size = 0;
  req.on('data', function (c) {
    size += c.length;
    if (size <= 2 * 1024 * 1024) chunks.push(c);
  });
  req.on('end', function () {
    try {
      queueHookLog(Buffer.concat(chunks));
      res.writeHead(200, { 'content-type': 'text/plain', 'cache-control': 'no-store' });
      res.end('ok');
    } catch (e) {
      log('HOOKLOG ERR ' + e.message);
      try { res.writeHead(500); res.end(); } catch (e2) { /* ignore */ }
    }
  });
  req.on('error', function () {
    try { res.writeHead(400); res.end(); } catch (e) { /* ignore */ }
  });
}

// --- game.html 改写（把主 SWF embed 换成本地 hook.swf） ------------------------

function decodeBody(body, encoding) {
  const enc = String(encoding || '').toLowerCase();
  try {
    if (enc === 'gzip') return zlib.gunzipSync(body);
    if (enc === 'deflate') return zlib.inflateSync(body);
    if (enc === 'br') return zlib.brotliDecompressSync(body);
  } catch (e) { /* 解不动就按原样返回 */ }
  return body;
}

async function handleGameHtml(req, res, target) {
  if (req.method !== 'GET') {
    handlePassthrough(req, res, target);
    return;
  }
  stats.pass++;
  (async function () {
    await acquire();
    try {
      const headers = forwardHeaders(req);
      delete headers['if-none-match'];
      delete headers['if-modified-since'];
      const pres = await forwardWithRetry(target, { method: 'GET', headers: headers }, null);
      const chunks = [];
      await new Promise(function (resolve, reject) {
        pres.on('data', function (c) { chunks.push(c); });
        pres.on('end', resolve);
        pres.on('error', reject);
      });
      const raw = Buffer.concat(chunks);

      if (pres.statusCode !== 200) {
        const h0 = filterHeaders(pres.headers);
        if (pres.headers['content-length']) h0['content-length'] = pres.headers['content-length'];
        res.writeHead(pres.statusCode, h0);
        res.end(raw);
        return;
      }

      const ctype = String(pres.headers['content-type'] || '');
      if (ctype && !/html/i.test(ctype)) {
        const h1 = filterHeaders(pres.headers);
        h1['content-length'] = raw.length;
        res.writeHead(200, h1);
        res.end(raw);
        return;
      }

      let body = decodeBody(raw, pres.headers['content-encoding']);
      let rewritten = false;
      if (hookFile()) {
        const out = rewriteGameHtml(body.toString('utf8'));
        if (out !== null) {
          body = Buffer.from(out, 'utf8');
          rewritten = true;
          stats.htmlRewrite++;
          log('HTML REWRITE ' + target + ' -> ' + HOOK_PATH);
        }
      }
      res.writeHead(200, {
        'content-type': ctype || 'text/html; charset=utf-8',
        'content-length': body.length,
        'cache-control': 'no-store'
      });
      res.end(body);
    } catch (e) {
      stats.err++;
      log('HTML-ERR ' + target + ' ' + e.message);
      try { res.writeHead(502); res.end(); } catch (e2) { /* ignore */ }
    } finally {
      release();
    }
  })();
}

// --- 入口 --------------------------------------------------------------------

function handleRequest(req, res) {
  // 显式代理下 Chromium 发绝对形式 URL；非绝对形式按 Host 补全。
  let target = req.url || '';
  if (!/^https?:\/\//i.test(target)) {
    target = 'http://' + (req.headers.host || '') + target;
  }
  let u;
  try { u = new URL(target); } catch (e) {
    res.writeHead(400); res.end(); return;
  }

  if (u.protocol !== 'http:') {
    handlePassthrough(req, res, target); // https 正常走 CONNECT，不会到这里
    return;
  }

  // 目标指回代理自身（Host 头被误用）→ 拒绝，防自环
  if (port && Number(u.port) === port && /^(127\.0\.0\.1|localhost)$/i.test(u.hostname)) {
    res.writeHead(400); res.end();
    return;
  }

  if (u.pathname === HOOK_PATH) {
    handleHook(req, res);
    return;
  }

  if (u.pathname === PATHFIND_PATH) {
    handlePathfind(req, res);
    return;
  }

  if (u.pathname === HOOKLOG_PATH) {
    handleHookLog(req, res);
    return;
  }

  if (u.pathname === pkAI.PREFIX || u.pathname.indexOf(pkAI.PREFIX + '/') === 0) {
    pkAI.handle(req, res, u.pathname);
    return;
  }

  if (u.pathname.indexOf(gameSession.PREFIX + '/') === 0) {
    gameSession.handle(req, res, u.pathname, {
      port: port,
      getSettings: sessionSettingsProvider,
      getModel: sessionModelProvider,
      log: dailyAgentLog
    });
    return;
  }

  if (GAME_HTML_RE.test(u.pathname)) {
    handleGameHtml(req, res, target);
    return;
  }

  // flash.cn = 重橙 Flash 中心（fpUpdate/flashupdate 检查）：必须放行，
  // 插件检查失败(502)时会弹「当前版本已不再支持，请升级至最新的Flash大厅版」遮罩。
  if (!QUIET_HOST.test(u.hostname)) log('REQ ' + target);

  // link.wanwan4399.com 等源站不可达导致 crossdomain.xml 超时 → Flash 拒绝
  // 后续 socket 安全策略，登录服务器永远断开。本地回放宽松策略，放行 socket。
  if (/\/crossdomain\.xml$/i.test(u.pathname)) {
    const body = '<?xml version="1.0"?>\n' +
      '<!DOCTYPE cross-domain-policy SYSTEM "http://www.adobe.com/xml/dtds/cross-domain-policy.dtd">\n' +
      '<cross-domain-policy>\n' +
      '  <site-control permitted-cross-domain-policies="all"/>\n' +
      '  <allow-access-from domain="*" to-ports="*"/>\n' +
      '  <allow-http-request-headers-from domain="*" headers="*"/>\n' +
      '</cross-domain-policy>\n';
    res.writeHead(200, {
      'content-type': 'text/x-cross-domain-policy',
      'content-length': Buffer.byteLength(body),
      'cache-control': 'no-store'
    });
    res.end(body);
    return;
  }

  // SWF 静态资源：内存缓存 + 请求合并（多开去重，不落盘）
  if (isSwfUrl(u.pathname)) {
    handleSwfCached(req, res, target);
    return;
  }
  handlePassthrough(req, res, target);
}

function handleConnect(req, socket, head) {
  const idx = req.url.lastIndexOf(':');
  const hostPart = idx > 0 ? req.url.slice(0, idx) : req.url;
  const p = idx > 0 ? parseInt(req.url.slice(idx + 1), 10) : 443;
  if (!QUIET_HOST.test(hostPart)) log('CONNECT ' + hostPart + ':' + p);
  // flash.cn 的 HTTPS 检查放行（同上：拦截会导致 EOL 弹窗遮罩）
  const up = net.connect(p, hostPart, function () {
    socket.write('HTTP/1.1 200 Connection Established\r\n\r\n');
    if (head) up.write(head);
    up.pipe(socket);
    socket.pipe(up);
  });
  up.on('error', function () { socket.destroy(); });
  socket.on('error', function () { up.destroy(); });
}

function start(opts) {
  opts = opts || {};
  logFn = opts.log || logFn;
  if (server) return Promise.resolve(port);

  return new Promise(function (resolve, reject) {
    server = http.createServer(handleRequest);
    server.on('connect', handleConnect);
    server.on('clientError', function (err, socket) {
      try { socket.end('HTTP/1.1 400 Bad Request\r\n\r\n'); } catch (e) { /* ignore */ }
    });
    server.once('error', reject);
    // opts.port：代理子进程（proxy-host.js）重启时沿用原端口；0 = 随机。
    server.listen(opts.port || 0, '127.0.0.1', function () {
      port = server.address().port;
      log('swf proxy listening on 127.0.0.1:' + port + ' (passthrough + hook inject)');
      log('secret-shop hook-log -> ' + resolveHookLogPath());
      resolve(port);
    });
  });
}

function stop() {
  log('swf proxy stop; stats=' + JSON.stringify(stats));
  if (server) {
    try { server.close(); } catch (e) { /* ignore */ }
    server = null;
    port = 0;
  }
}

module.exports = {
  start: start,
  stop: stop,
  getPort: function () { return port; },
  setSessionProviders: function (settingsProvider, modelProvider, logProvider) {
    sessionSettingsProvider = typeof settingsProvider === 'function' ? settingsProvider : sessionSettingsProvider;
    sessionModelProvider = typeof modelProvider === 'function' ? modelProvider : sessionModelProvider;
    dailyAgentLog = typeof logProvider === 'function' ? logProvider : dailyAgentLog;
  },
  getStats: function () { return Object.assign({}, stats); },
  _internals: {
    rewriteGameHtml: rewriteGameHtml,
    HOOK_PATH: HOOK_PATH,
    HOOK_FILE: HOOK_FILE
  }
};
