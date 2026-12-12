'use strict';

// Start one loopback learning service, shared by all game windows and future launches.
const fs = require('fs');
const path = require('path');
const http = require('http');
const childProcess = require('child_process');
let pending = null;

function health() {
  return new Promise(function (resolve) {
    const req = http.get('http://127.0.0.1:8766/health', function (res) {
      let body = '';
      res.on('data', function (chunk) { body += chunk; });
      res.on('end', function () {
        try { resolve(JSON.parse(body)); } catch (_) { resolve(null); }
      });
      res.on('error', function () { resolve(null); });
    });
    req.setTimeout(1500, function () { req.destroy(); });
    req.on('error', function () { resolve(null); });
  });
}

async function start(options) {
  const log = options.log || console.log;
  const existing = await health();
  if (existing && existing.ok) {
    log(existing.service === 'maiyatang-local-learning'
      ? '[后台学习] 已连接现有本地服务'
      : '[后台学习] 旧版Python服务占用8766，请重启该服务以启用自动学习');
    return existing;
  }
  const root = process.env.MAIYATANG_AI_HOME || path.resolve(__dirname, '../../../maiyatang-ai');
  if (!fs.existsSync(path.join(root, 'server.py'))) {
    log('[后台学习] 未找到 ' + root + '/server.py；可设置 MAIYATANG_AI_HOME');
    return null;
  }
  const fd = fs.openSync(options.logFile, 'a');
  let child;
  try {
    child = childProcess.spawn(process.env.MAIYATANG_PYTHON || 'python', ['-B', 'server.py'], {
      cwd: root, detached: true, windowsHide: true, stdio: ['ignore', fd, fd],
      env: Object.assign({}, process.env, { OPENBLAS_NUM_THREADS: '1', OMP_NUM_THREADS: '1' })
    });
    child.on('error', function (err) { log('[后台学习] Python启动失败：' + err.message); });
    child.unref();
  } finally {
    fs.closeSync(fd);
  }
  // The helper stays alive after launcher exit so pending records/training can finish.
  for (let i = 0; i < 20; i++) {
    await new Promise(function (resolve) { setTimeout(resolve, 250); });
    const ready = await health();
    if (ready && ready.service === 'maiyatang-local-learning') {
      log('[后台学习] 本地采集/训练服务已启动，TCP 8767');
      return ready;
    }
    if (child.exitCode !== null) break;
  }
  log('[后台学习] 服务未就绪，请查看 ' + options.logFile);
  return null;
}

function ensureStarted(options) {
  if (!pending) {
    pending = start(options).finally(function () { pending = null; });
  }
  return pending;
}

module.exports = { ensureStarted };
