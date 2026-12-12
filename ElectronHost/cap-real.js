'use strict';
// 真服抓包：ptlogin → 打开游戏 → 进主城 → 轮询 hook-log 实时打印 netcap 输出。
//
// 与 test-login.js 的区别：
//   1) 账号用 --user/--pass 传入（默认走 accounts.json 第一个）；
//   2) 全程 tail hook-log-<port>.txt 并把每一行打到 stdout —— 这是判断
//      NetCapture v2 有没有挂上 socketReadData 的唯一实时依据
//      （v1 的教训：日志只在成功时才有输出，失败全静默，无法定位）；
//   3) 进主城后自动依次触发背包 / 武魂殿 / 副本，把关注协议打出来。
//
// 用法：
//   electron . cap-real.js --user 1721536358 --pass 18261487135Wei
const { app } = require('electron');
const path = require('path');
const fs = require('fs');

const flash = require('./src/flash');
const flashPath = flash.resolveFlashPath();
if (flashPath) {
  app.commandLine.appendSwitch('ppapi-flash-path', flashPath);
  const fv = flash.resolveFlashVersion(flashPath);
  if (fv) app.commandLine.appendSwitch('ppapi-flash-version', fv);
  app.commandLine.appendSwitch('allow-file-access-from-files');
  app.commandLine.appendSwitch('allow-running-insecure-content');
  console.log('[cap] flash plugin: ' + flashPath + (fv ? ' (v' + fv + ')' : ''));
} else {
  console.log('[cap] flash plugin NOT FOUND');
}

const loginService = require('./src/login-service');
const resourceManager = require('./src/resource-manager');
const swfProxy = require('./src/swf-proxy');
const { GameWindowManager } = require('./src/game-window');
const logger = require('./src/logger');

function cliArg(name, fallback) {
  const i = process.argv.indexOf(name);
  if (i >= 0 && i + 1 < process.argv.length) return process.argv[i + 1];
  return fallback;
}
const USERNAME = cliArg('--user', null);
const PASSWORD = cliArg('--pass', null);

function delay(ms) { return new Promise(r => setTimeout(r, ms)); }

async function clickAt(gw, x, y) {
  const wc = gw.win.webContents;
  try {
    if (!gw._cdpOn) { await wc.debugger.attach('1.3'); gw._cdpOn = true; }
    await wc.debugger.sendCommand('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y, button: 'none', clickCount: 0 });
    await delay(120);
    await wc.debugger.sendCommand('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', clickCount: 1, buttons: 1 });
    await delay(80);
    await wc.debugger.sendCommand('Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', clickCount: 1, buttons: 0 });
    console.log('[cap] click ' + x + ',' + y);
    return;
  } catch (e) { /* fall through */ }
  wc.sendInputEvent({ type: 'mouseMove', x, y });
  await delay(250);
  wc.sendInputEvent({ type: 'mouseDown', x, y, button: 'left', clickCount: 1 });
  await delay(90);
  wc.sendInputEvent({ type: 'mouseUp', x, y, button: 'left', clickCount: 1 });
  console.log('[cap] input-click ' + x + ',' + y);
}

const manager = new GameWindowManager();
const SHOT_DIR = path.join(__dirname, 'cap-record');
let hookLogFile = null;
let hookLogOffset = 0;

function tailHookLog() {
  if (!hookLogFile) return;
  try {
    if (!fs.existsSync(hookLogFile)) return;
    const st = fs.statSync(hookLogFile);
    if (st.size < hookLogOffset) hookLogOffset = 0; // 文件被重建
    if (st.size === hookLogOffset) return;
    const fd = fs.openSync(hookLogFile, 'r');
    const buf = Buffer.alloc(st.size - hookLogOffset);
    fs.readSync(fd, buf, 0, buf.length, hookLogOffset);
    fs.closeSync(fd);
    hookLogOffset = st.size;
    const lines = buf.toString('utf8').split(/\r?\n/).filter(Boolean);
    for (const l of lines) console.log('  HOOK| ' + l);
  } catch (e) { /* ignore */ }
}

function hookHas(needle) {
  if (!hookLogFile || !fs.existsSync(hookLogFile)) return false;
  try { return fs.readFileSync(hookLogFile, 'utf8').indexOf(needle) >= 0; }
  catch (e) { return false; }
}

app.whenReady().then(async () => {
  if (!USERNAME || !PASSWORD) {
    console.log('[cap] --user and --pass required');
    app.quit();
    return;
  }
  fs.mkdirSync(SHOT_DIR, { recursive: true });

  console.log('[cap] init resource manager...');
  try {
    await resourceManager.init({ userData: app.getPath('userData'), log: m => logger.append('cap-real.log', m) });
  } catch (e) { console.log('[cap] resource init failed: ' + e.message); }

  let proxyPort = 0;
  try {
    proxyPort = await swfProxy.start({ resource: resourceManager, log: m => logger.append('cap-real.log', m) });
  } catch (e) {
    console.log('[cap] proxy failed: ' + e.message);
    swfProxy.stop();
  }
  hookLogFile = path.join(__dirname, 'src', 'hook', 'dist', 'hook-log-' + proxyPort + '.txt');
  console.log('[cap] proxy port=' + proxyPort + ' hookLog=' + hookLogFile);
  // 实时 tail，贯穿整个会话
  setInterval(tailHookLog, 500);

  console.log('[cap] ptlogin user=' + USERNAME);
  let result;
  try {
    result = await loginService.invokePtlogin(USERNAME, PASSWORD);
  } catch (e) {
    console.log('[cap] ptlogin threw: ' + e.message);
    app.quit(); return;
  }
  console.log('[cap] ptlogin ok=' + result.ok +
    (result.needCaptcha ? ' needCaptcha=true' : '') +
    (result.error ? ' error=' + result.error : ''));
  if (!result.ok) { await delay(2000); app.quit(); return; }

  const gw = manager.open({ username: USERNAME, uid: USERNAME, cookies: result.cookies });
  console.log('[cap] game window opened, log=' + gw.logFile);
  try { gw.win.show(); gw.win.focus(); } catch (e) {}

  async function shot(name) {
    try {
      const img = await gw.win.webContents.capturePage();
      const f = path.join(SHOT_DIR, name);
      fs.writeFileSync(f, img.toPNG());
      console.log('[cap] shot -> ' + f);
    } catch (e) { console.log('[cap] shot failed: ' + e.message); }
  }

  console.log('[cap] waiting 40s for Flash load...');
  await delay(40000);
  await shot('cap-1-loaded.png');
  console.log('[cap] netcap attached yet? ' + hookHas('已挂监听'));

  // —— 登录流程：选服 GO → 进入游戏 ——
  try { gw.win.focus(); } catch (e) {}
  await delay(400);
  await clickAt(gw, 634, 501);
  await delay(10000);
  await shot('cap-2-go.png');

  for (const [x, y] of [[500, 400], [620, 430], [500, 450], [550, 420], [500, 430], [600, 440]]) {
    await clickAt(gw, x, y);
    await delay(3500);
  }
  await shot('cap-3-enter.png');
  console.log('[cap] netcap attached? ' + hookHas('已挂监听') + ' / protos seen? ' + hookHas('proto='));

  // 等进主城：netcap 挂上 socketReadData 后会持续出 proto=
  console.log('[cap] waiting for netcap attach + proto traffic (60s)...');
  for (let i = 0; i < 20; i++) {
    await delay(3000);
    if (hookHas('已挂监听') && hookHas('proto=')) { console.log('[cap] CAPTURING at iter ' + i); break; }
  }
  await shot('cap-4-ingame.png');

  // —— 触发玩法：背包 → 武魂殿 —— 背包热键 B ——
  async function pressKey(key, keyCode, ctrl) {
    const wc = gw.win.webContents;
    try {
      if (!gw._cdpOn) { await wc.debugger.attach('1.3'); gw._cdpOn = true; }
      const mods = ctrl ? 2 : 0;
      await wc.debugger.sendCommand('Input.dispatchKeyEvent', {
        type: 'rawKeyDown', windowsVirtualKeyCode: keyCode, code: key, key: key, modifiers: mods
      });
      await delay(100);
      await wc.debugger.sendCommand('Input.dispatchKeyEvent', {
        type: 'keyUp', windowsVirtualKeyCode: keyCode, code: key, key: key, modifiers: mods
      });
      console.log('[cap] key=' + key + (ctrl ? ' +CTRL' : ''));
      return;
    } catch (e) { console.log('[cap] key failed: ' + e.message); }
    const modsArr = ctrl ? ['control'] : [];
    wc.sendInputEvent({ type: 'keyDown', keyCode: key, modifiers: modsArr });
    await delay(100);
    wc.sendInputEvent({ type: 'keyUp', keyCode: key, modifiers: modsArr });
    console.log('[cap] input key=' + key);
  }

  await pressKey('B', 66, false);
  await delay(6000);
  await shot('cap-5-bag.png');
  await pressKey('B', 66, false);
  await delay(3000);

  await delay(15000);
  await shot('cap-6-final.png');

  // —— 汇总 ——
  console.log('[cap] ===== hook-log summary =====');
  try {
    if (fs.existsSync(hookLogFile)) {
      const txt = fs.readFileSync(hookLogFile, 'utf8');
      const lines = txt.split(/\r?\n/).filter(Boolean);
      console.log('[cap] total lines=' + lines.length);
      const protos = {};
      for (const l of lines) {
        const m = /proto=(\d+) len=(\d+)/.exec(l);
        if (m) { protos[m[1]] = (protos[m[1]] || 0) + 1; }
      }
      console.log('[cap] proto histogram: ' + JSON.stringify(protos));
      console.log('[cap] full hookLog=' + hookLogFile);
    } else {
      console.log('[cap] hook-log NOT FOUND: ' + hookLogFile);
    }
  } catch (e) { console.log('[cap] summary err: ' + e.message); }

  console.log('[cap] keeping window open');
});

app.on('window-all-closed', () => {});
