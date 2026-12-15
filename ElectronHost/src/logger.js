'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');

// Buffered line logger: callers never touch the disk directly. Lines are
// accumulated in memory and flushed to an O_APPEND fd every FLUSH_MS (or as
// soon as a buffer grows past FLUSH_BYTES).
//
// 2026-12-15 网络波动修复：周期性 flush 改为异步写（fs.write 回调），主进程
// 事件循环不再被日志 I/O 阻塞——多开时 6 个游戏窗口的代理转发与日志写入同在
// 主进程，任何同步写都会让所有窗口的实时包同时延迟。flushSync() 保留给退出
// 路径（before-quit）做最终落盘。
const FLUSH_MS = 250;
const FLUSH_BYTES = 32 * 1024;

const buffers = new Map(); // file -> pending string
const fds = new Map();     // file -> fd (opened lazily, O_APPEND)
const chains = new Map();  // file -> Promise（同一文件的异步写串行排队，保证行序）
let timer = null;

function tmpFile(name) {
  return path.join(os.tmpdir(), name);
}

function openFd(file) {
  let fd = fds.get(file);
  if (fd === undefined) {
    try {
      fd = fs.openSync(file, 'a');
      fds.set(file, fd);
    } catch (e) {
      return -1; // ignore logging failures
    }
  }
  return fd;
}

// 异步写：不阻塞事件循环；同一文件按提交顺序排队，避免乱序。
function writeOutAsync(file, data) {
  const prev = chains.get(file) || Promise.resolve();
  const job = prev.then(function () {
    return new Promise(function (resolve) {
      const fd = openFd(file);
      if (fd < 0) return resolve();
      fs.write(fd, data, function () { resolve(); }); // 写失败忽略：日志不能影响业务
    });
  });
  chains.set(file, job);
  job.then(function () {
    if (chains.get(file) === job) chains.delete(file);
  }, function () { /* ignore */ });
}

// 退出路径专用：同步写，保证进程退出前落盘。
// 注意：若恰有在途异步写，退出前最后一次 flush 的行序可能与之交错（仅日志
// 顺序问题，O_APPEND 整块追加不会产生内容损坏）。
function writeOutSync(file, data) {
  const fd = openFd(file);
  if (fd < 0) return;
  try {
    fs.writeSync(fd, data);
  } catch (e) {
    // ignore logging failures
  }
}

function drainBuffers(writer) {
  const entries = [];
  buffers.forEach(function (data, file) {
    buffers.delete(file);
    entries.push([file, data]);
  });
  for (let i = 0; i < entries.length; i++) writer(entries[i][0], entries[i][1]);
}

function flushSync() {
  if (timer !== null) {
    clearTimeout(timer);
    timer = null;
  }
  drainBuffers(writeOutSync);
}

function flushAsync() {
  if (timer !== null) {
    clearTimeout(timer);
    timer = null;
  }
  drainBuffers(writeOutAsync);
}

function schedule() {
  if (timer !== null) return;
  timer = setTimeout(flushAsync, FLUSH_MS);
}

function append(file, msg) {
  const line = '[' + new Date().toString() + '] ' + msg + '\n';
  const prev = buffers.get(file);
  const data = prev ? prev + line : line;
  buffers.set(file, data);
  if (data.length >= FLUSH_BYTES) {
    flushAsync(); // 大缓冲立即异步刷出，不阻塞事件循环
  } else {
    schedule();
  }
}

module.exports = { tmpFile, append, flushSync };
