'use strict';
const fs = require('fs');
const path = require('path');
const asar = require('@electron/asar');
const buildDir = path.join(__dirname, '..', 'build');
const dirs = fs.readdirSync(buildDir).filter(function (d) { return d.indexOf('win32-ia32') >= 0; });
const p = path.join(buildDir, dirs[0], 'resources', 'app.asar');
const main = asar.extractFile(p, 'src/main.js').toString('utf8');
// handle 可能被混淆成 ['handle'] 或 _0x['xxx']
for (const kw of ['ipcMain', 'handle', 'game-agent-request', 'agent-request', 'dispatchKnowledge', 'gameSessionBridge']) {
  console.log(kw + ':', main.indexOf(kw));
}
// 打印含 handle 的片段
let i = main.indexOf('handle');
console.log('--- around handle ---');
console.log(i >= 0 ? main.slice(Math.max(0, i - 120), i + 160) : 'none');
// ipcMain 的所有出现
let pos = 0, hits = [];
while ((pos = main.indexOf('ipcMain', pos)) >= 0) { hits.push(pos); pos += 7; }
console.log('ipcMain hits:', hits.length, hits.slice(0, 20));
for (const h of hits.slice(0, 6)) console.log('  ', main.slice(h, h + 90));
