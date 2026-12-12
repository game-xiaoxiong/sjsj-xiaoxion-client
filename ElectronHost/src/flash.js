'use strict';

const fs = require('fs');
const path = require('path');

// Locate the Pepper Flash (PPAPI) plugin used to give Chromium 87 a real Flash player.
// Search order:
//   1. MAIYATANG_FLASH_PATH env override
//   2. <app resources>/flash/<plugin file>  (packaged via --extra-resource)
//   3. ElectronHost/resources/flash/<plugin file> (dev tree)
//   4. System PPAPI installation matching the Electron process architecture
// Prefer the tested bundled build over system plugins with upgrade overlays.
const PLUGIN_FILE = process.platform === 'win32' ? 'pepflashplayer.dll'
  : process.platform === 'linux' ? 'pepflashplayer.so'
    : 'pepflashplayer.plugin';

function systemCandidates() {
  if (process.platform !== 'win32') return [];
  const windows = process.env.SystemRoot || 'C:\\Windows';
  const folders = process.arch === 'ia32' ? ['SysWOW64', 'System32'] : ['System32'];
  const bits = process.arch === 'ia32' ? '32' : '64';
  const list = [];
  for (const folder of folders) {
    const dir = path.join(windows, folder, 'Macromed', 'Flash');
    try {
      const files = fs.readdirSync(dir).filter(function (name) {
        return new RegExp('^pepflashplayer' + bits + '_[0-9]+_[0-9]+_[0-9]+_[0-9]+\\.dll$', 'i').test(name);
      });
      files.sort(function (a, b) {
        const av = a.match(/_(\d+)_(\d+)_(\d+)_(\d+)\.dll$/i);
        const bv = b.match(/_(\d+)_(\d+)_(\d+)_(\d+)\.dll$/i);
        for (let i = 1; i <= 4; i++) {
          const delta = Number(bv[i]) - Number(av[i]);
          if (delta) return delta;
        }
        return 0;
      });
      files.forEach(function (name) { list.push(path.join(dir, name)); });
      list.push(path.join(dir, PLUGIN_FILE));
    } catch (e) { /* No system PPAPI installation in this directory. */ }
  }
  return list;
}

// Inspect the DLL itself: a 64-bit plugin cannot load in 32-bit Electron.
function matchesArchitecture(file) {
  if (process.platform !== 'win32') return true;
  let fd;
  try {
    fd = fs.openSync(file, 'r');
    const dos = Buffer.alloc(64);
    if (fs.readSync(fd, dos, 0, dos.length, 0) !== dos.length || dos.readUInt16LE(0) !== 0x5a4d) return false;
    const pe = Buffer.alloc(6);
    if (fs.readSync(fd, pe, 0, pe.length, dos.readUInt32LE(0x3c)) !== pe.length || pe.readUInt32LE(0) !== 0x4550) return false;
    const machines = { ia32: 0x14c, x64: 0x8664, arm64: 0xaa64 };
    return pe.readUInt16LE(4) === machines[process.arch];
  } catch (e) {
    return false;
  } finally {
    if (fd !== undefined) fs.closeSync(fd);
  }
}

function candidates() {
  const list = [];
  if (process.env.MAIYATANG_FLASH_PATH) {
    list.push(process.env.MAIYATANG_FLASH_PATH);
  }
  if (process.resourcesPath) {
    list.push(path.join(process.resourcesPath, 'flash', PLUGIN_FILE));
  }
  list.push(path.join(__dirname, '..', 'resources', 'flash', PLUGIN_FILE));
  list.push.apply(list, systemCandidates());
  const out = [];
  for (let i = 0; i < list.length; i++) {
    if (list[i] && out.indexOf(list[i]) < 0) out.push(list[i]);
  }
  return out;
}

function resolveFlashPath() {
  const list = candidates();
  for (let i = 0; i < list.length; i++) {
    try {
      // Windows/Linux plugins are single files; on macOS the plugin is a
      // .plugin bundle directory (Contents/MacOS/PepperFlashPlayer inside).
      if (fs.existsSync(list[i]) && matchesArchitecture(list[i])) return list[i];
    } catch (e) {
      // keep looking
    }
  }
  return null;
}

// Version from manifest.json shipped next to the plugin (used for the
// ppapi-flash-version switch).
function resolveFlashVersion(flashPath) {
  if (!flashPath) return null;
  const version = /pepflashplayer(?:32|64)_(\d+)_(\d+)_(\d+)_(\d+)\.dll$/i.exec(path.basename(flashPath));
  if (version) return version.slice(1).join('.');
  try {
    const dir = fs.existsSync(flashPath) && fs.statSync(flashPath).isDirectory()
      ? flashPath
      : path.dirname(flashPath);
    const manifest = path.join(dir, 'manifest.json');
    const alt = path.join(path.dirname(dir), 'manifest.json');
    const file = fs.existsSync(manifest) ? manifest : (fs.existsSync(alt) ? alt : null);
    if (!file) return null;
    const json = JSON.parse(fs.readFileSync(file, 'utf8'));
    return json.version || null;
  } catch (e) {
    return null;
  }
}

module.exports = { resolveFlashPath, resolveFlashVersion, candidates };
