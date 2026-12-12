'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');

// Buffered line logger: callers never touch the disk directly. Lines are
// accumulated in memory and flushed to an O_APPEND fd every FLUSH_MS (or as
// soon as a buffer grows past FLUSH_BYTES), so a console/probe flood costs at
// most a few write syscalls per second on the main process instead of one
// open/write/close per line.
const FLUSH_MS = 250;
const FLUSH_BYTES = 32 * 1024;

const buffers = new Map(); // file -> pending string
const fds = new Map();     // file -> fd (opened lazily, O_APPEND)
let timer = null;

function tmpFile(name) {
  return path.join(os.tmpdir(), name);
}

function writeOut(file, data) {
  let fd = fds.get(file);
  if (fd === undefined) {
    try {
      fd = fs.openSync(file, 'a');
      fds.set(file, fd);
    } catch (e) {
      return; // ignore logging failures
    }
  }
  try {
    fs.writeSync(fd, data);
  } catch (e) {
    // ignore logging failures
  }
}

function flushSync() {
  if (timer !== null) {
    clearTimeout(timer);
    timer = null;
  }
  buffers.forEach(function (data, file) {
    buffers.delete(file);
    writeOut(file, data);
  });
}

function schedule() {
  if (timer !== null) return;
  timer = setTimeout(flushSync, FLUSH_MS);
}

function append(file, msg) {
  const line = '[' + new Date().toString() + '] ' + msg + '\n';
  const prev = buffers.get(file);
  const data = prev ? prev + line : line;
  buffers.set(file, data);
  if (data.length >= FLUSH_BYTES) {
    flushSync();
  } else {
    schedule();
  }
}

module.exports = { tmpFile, append, flushSync };
