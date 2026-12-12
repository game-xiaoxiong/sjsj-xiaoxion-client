// 混淆打包前的 JS 源码，防止源码泄露。
// 用法: node obfuscate.js [--restore]
//   无参数: 混淆 src/ 和 renderer/ 下所有 .js，原文件备份为 .bak
//   --restore: 从 .bak 恢复原始文件，删除 .bak

const fs = require('fs');
const path = require('path');
const JavaScriptObfuscator = require('javascript-obfuscator');

const ROOT = __dirname;
const TARGETS = ['src', 'renderer'];

const OBFUSCATION_OPTIONS = {
  compact: true,
  controlFlowFlattening: true,
  controlFlowFlatteningThreshold: 0.5,
  stringArray: true,
  stringArrayEncoding: ['base64'],
  stringArrayRotate: true,
  stringArrayShuffle: true,
  stringArrayThreshold: 0.75,
  stringArrayCallsTransform: true,
  stringArrayCallsTransformThreshold: 0.75,
  target: 'browser',
  ecmaVersion: 2015,
  sourceMap: false,
  sourceMapMode: 'separate',
  sourceMapName: ''
};

function findJsFiles(dir, base) {
  const results = [];
  if (!fs.existsSync(dir)) return results;
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    const rel = path.relative(base, full);
    if (entry.isDirectory()) {
      // 跳过 node_modules、dist、build 等
      if (entry.name === 'node_modules' || entry.name === 'dist' || entry.name === 'build' ||
          entry.name.startsWith('build-') || entry.name === '.git') continue;
      results.push(...findJsFiles(full, base));
    } else if (entry.isFile() && entry.name.endsWith('.js') && !entry.name.endsWith('.bak') &&
               entry.name !== 'obfuscate.js') {
      results.push(rel);
    }
  }
  return results;
}

function obfuscate() {
  console.log('==> Obfuscating JS sources...');
  let count = 0;
  for (const target of TARGETS) {
    const dir = path.join(ROOT, target);
    const files = findJsFiles(dir, ROOT);
    for (const rel of files) {
      const full = path.join(ROOT, rel);
      const src = fs.readFileSync(full, 'utf8');
      const bak = full + '.bak';
      fs.writeFileSync(bak, src, 'utf8');
      const obfuscated = JavaScriptObfuscator.obfuscate(src, OBFUSCATION_OPTIONS).getObfuscatedCode();
      fs.writeFileSync(full, obfuscated, 'utf8');
      count++;
      console.log('  ' + rel);
    }
  }
  console.log('==> Obfuscated ' + count + ' files');
}

function restore() {
  console.log('==> Restoring JS sources...');
  let count = 0;
  for (const target of TARGETS) {
    const dir = path.join(ROOT, target);
    if (!fs.existsSync(dir)) continue;
    const walk = (d) => {
      for (const entry of fs.readdirSync(d, { withFileTypes: true })) {
        const full = path.join(d, entry.name);
        if (entry.isDirectory()) {
          if (entry.name === 'node_modules' || entry.name === 'dist' || entry.name === 'build' ||
              entry.name.startsWith('build-') || entry.name === '.git') continue;
          walk(full);
        } else if (entry.isFile() && entry.name.endsWith('.bak')) {
          const orig = full.slice(0, -4); // remove .bak
          fs.renameSync(full, orig);
          count++;
        }
      }
    };
    walk(dir);
  }
  console.log('==> Restored ' + count + ' files');
}

if (process.argv.includes('--restore')) {
  restore();
} else {
  obfuscate();
}
