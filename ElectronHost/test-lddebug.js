'use strict';
// LD_DEBUG 漏洞三折实测：ptlogin → 打开游戏 → 进服/进游戏 → F3 进副本(战斗场景)
// → Ctrl+F2 触发漏洞三折（伪造技能ID+双击注入+全屏命中）→ 轮询 hook 日志 + 截图
// 录制实际效果：双击数注入、扫怪发送包数、怪物击杀、伤害结算
const { app } = require('electron');
const path = require('path');
const fs = require('fs');

const flash = require('./src/flash');
const flashPath = flash.resolveFlashPath();
if (flashPath) {
  app.commandLine.appendSwitch('ppapi-flash-path', flashPath);
  const flashVersion = flash.resolveFlashVersion(flashPath);
  if (flashVersion) app.commandLine.appendSwitch('ppapi-flash-version', flashVersion);
  app.commandLine.appendSwitch('allow-file-access-from-files');
  app.commandLine.appendSwitch('allow-running-insecure-content');
  console.log('[test-ld] flash plugin: ' + flashPath + (flashVersion ? ' (v' + flashVersion + ')' : ''));
} else {
  console.log('[test-ld] flash plugin NOT FOUND');
}

const loginService = require('./src/login-service');
const resourceManager = require('./src/resource-manager');
const swfProxy = require('./src/swf-proxy');
const { GameWindowManager } = require('./src/game-window');
const logger = require('./src/logger');
const localLearning = require('./src/local-learning');

function loadAccounts() {
  const cands = [
    path.join(process.env.APPDATA || '', '小熊酱登录器', 'accounts.json'),
    path.join(__dirname, 'resources', 'accounts.json')
  ];
  for (const p of cands) {
    try {
      if (p && fs.existsSync(p)) {
        const arr = JSON.parse(fs.readFileSync(p, 'utf8'));
        if (Array.isArray(arr) && arr.length) {
          console.log('[test-ld] loaded accounts from ' + p + ' count=' + arr.length);
          return arr;
        }
      }
    } catch (e) {
      console.log('[test-ld] loadAccounts err ' + p + ': ' + e.message);
    }
  }
  console.log('[test-ld] loadAccounts: none found');
  return [];
}

const ACCOUNTS = loadAccounts();
let ACC_INDEX = -1;
{
  const i = process.argv.indexOf('--acc');
  if (i >= 0 && process.argv[i + 1]) ACC_INDEX = parseInt(process.argv[i + 1], 10);
}
if (!(ACC_INDEX >= 0 && ACC_INDEX < ACCOUNTS.length)) {
  ACC_INDEX = ACCOUNTS.findIndex(a => a && a.Username === '135343597989');
  if (ACC_INDEX < 0) ACC_INDEX = 0;
}
const ACCOUNT = ACCOUNTS[ACC_INDEX] || null;
const USERNAME = ACCOUNT ? ACCOUNT.Username : '135343597989';
const PASSWORD = ACCOUNT ? ACCOUNT.Password : '';
console.log('[test-ld] using account[' + ACC_INDEX + '] user=' + USERNAME
  + ' note=' + (ACCOUNT && ACCOUNT.Note ? ACCOUNT.Note : '?'));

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
    console.log('[test-ld] cdp-click ' + x + ',' + y);
    return;
  } catch (e) {}
  wc.sendInputEvent({ type: 'mouseMove', x, y });
  await delay(300);
  wc.sendInputEvent({ type: 'mouseDown', x, y, button: 'left', clickCount: 1 });
  await delay(100);
  wc.sendInputEvent({ type: 'mouseUp', x, y, button: 'left', clickCount: 1 });
  console.log('[test-ld] input-click ' + x + ',' + y);
}

async function clickScan(gw, points) {
  for (const [x, y] of points) {
    await clickAt(gw, x, y);
    await delay(800);
  }
}

// 发送功能键（F2/F3...），可选 Ctrl 修饰
async function pressKey(gw, key, keyCode, ctrl) {
  const wc = gw.win.webContents;
  try {
    if (!gw._cdpOn) { await wc.debugger.attach('1.3'); gw._cdpOn = true; }
    const mods = ctrl ? 2 : 0;
    if (ctrl) {
      // 必须先按 Ctrl（CDP modifiers 只表示修饰状态，Flash 的 e.ctrlKey 取决于真正按下 Ctrl 键）
      await wc.debugger.sendCommand('Input.dispatchKeyEvent', {
        type: 'rawKeyDown', windowsVirtualKeyCode: 17, code: 'ControlLeft', key: 'Control', modifiers: 2
      });
      await delay(80);
    }
    await wc.debugger.sendCommand('Input.dispatchKeyEvent', {
      type: 'rawKeyDown', windowsVirtualKeyCode: keyCode, code: key, key: key, modifiers: mods
    });
    await delay(100);
    await wc.debugger.sendCommand('Input.dispatchKeyEvent', {
      type: 'keyUp', windowsVirtualKeyCode: keyCode, code: key, key: key, modifiers: mods
    });
    if (ctrl) {
      await delay(80);
      await wc.debugger.sendCommand('Input.dispatchKeyEvent', {
        type: 'keyUp', windowsVirtualKeyCode: 17, code: 'ControlLeft', key: 'Control', modifiers: 0
      });
    }
    console.log('[test-ld] cdp key=' + key + (ctrl ? ' +CTRL' : ''));
    return;
  } catch (e) {
    console.log('[test-ld] cdp ' + key + ' failed: ' + e.message);
  }
  const modsArr = ctrl ? ['control'] : [];
  wc.sendInputEvent({ type: 'keyDown', keyCode: key, modifiers: modsArr });
  await delay(100);
  wc.sendInputEvent({ type: 'keyUp', keyCode: key, modifiers: modsArr });
  console.log('[test-ld] input key=' + key + (ctrl ? ' +CTRL' : ''));
}

const manager = new GameWindowManager();
const RECORD_DIR = path.join(__dirname, '..', '..', 'sj-source', 'lddebug-record');

app.whenReady().then(async () => {
  fs.mkdirSync(RECORD_DIR, { recursive: true });
  await localLearning.ensureStarted({ log: m => console.log(m), logFile: logger.tmpFile('maiyatang_ld.log') });
  console.log('[test-ld] init resource manager...');
  try {
    await resourceManager.init({ userData: app.getPath('userData'), log: m => logger.append('test-ld.log', m) });
  } catch (e) {
    console.log('[test-ld] resource init failed: ' + e.message);
  }

  let proxyPort = 0;
  try {
    proxyPort = await swfProxy.start({ resource: resourceManager, log: m => logger.append('test-ld.log', m) });
  } catch (e) {
    console.log('[test-ld] proxy failed: ' + e.message);
    swfProxy.stop();
  }
  const hookLogFile = path.join(__dirname, 'src', 'hook', 'dist', 'hook-log-' + proxyPort + '.txt');
  console.log('[test-ld] proxy port=' + proxyPort + ' hookLog=' + hookLogFile);

  console.log('[test-ld] ptlogin user=' + USERNAME + ' accIndex=' + ACC_INDEX + '/' + ACCOUNTS.length);
  let result;
  try {
    result = await loginService.invokePtlogin(USERNAME, PASSWORD);
  } catch (e) {
    console.log('[test-ld] ptlogin threw: ' + e.message);
    app.quit(); return;
  }
  console.log('[test-ld] ptlogin ok=' + result.ok +
    (result.needCaptcha ? ' needCaptcha=true' : '') +
    (result.error ? ' error=' + result.error : ''));
  if (!result.ok) { await delay(2000); app.quit(); return; }

  const gw = manager.open({ username: USERNAME, uid: USERNAME, cookies: result.cookies });
  console.log('[test-ld] game window opened, log=' + gw.logFile);

  try { gw.win.show(); gw.win.focus(); gw.win.setAlwaysOnTop(true); } catch (e) {}
  try { await gw.win.webContents.debugger.attach('1.3'); gw._cdpOn = true; console.log('[test-ld] CDP attached'); } catch (e) {}

  async function shot(name) {
    try {
      const img = await gw.win.webContents.capturePage();
      const f = path.join(RECORD_DIR, name);
      fs.writeFileSync(f, img.toPNG());
      console.log('[test-ld] screenshot -> ' + f);
    } catch (e) { console.log('[test-ld] screenshot failed: ' + e.message); }
  }

  console.log('[test-ld] waiting 40s for Flash load...');
  await delay(40000);
  await shot('ld-1-loaded.png');

  try { gw.win.focus(); } catch (e) {}
  await delay(500);

  // 选服：点 GO
  await clickAt(gw, 634, 501);
  await delay(10000);
  await shot('ld-2-after-go.png');

  // 角色选择/进入游戏
  await clickScan(gw, [[500, 400], [620, 430], [500, 450], [550, 420]]);
  await delay(5000);
  await shot('ld-3-enter1.png');
  await clickScan(gw, [[500, 430], [600, 440]]);
  await delay(5000);
  await shot('ld-5-ingame.png');

  // 开启 F2 天命兽剧情副本（可靠进入战斗场景，产生怪物）
  console.log('[test-ld] press F2 to enter TianMing dungeon...');
  await pressKey(gw, 'F2', 113, false);
  await delay(25000);
  await shot('ld-6-battle.png');

  // 轮询 LD_DEBUG 安装状态（等待 game 本体加载 / 类解析）
  console.log('[test-ld] wait for LD_DEBUG install...');
  for (let i = 0; i < 10; i++) {
    try {
      if (fs.existsSync(hookLogFile)) {
        const txt = fs.readFileSync(hookLogFile, 'utf8');
        if (txt.indexOf('[LD_DEBUG] 已加载') >= 0) {
          console.log('[test-ld] LD_DEBUG INSTALLED at iter ' + i);
          break;
        }
        const ldDiag = txt.split(/\r?\n/).filter(l => l.indexOf('周期诊断') >= 0).slice(-2);
        if (ldDiag.length) ldDiag.forEach(l => console.log('[test-ld]   DIAG> ' + l));
      }
    } catch (e) {}
    await delay(3000);
  }
  await shot('ld-6b-wait.png');

  // 确认进入战斗场景（spam 要求 me.maxHP>0；天命兽日志有"进入战斗"标志）
  console.log('[test-ld] wait for battle scene...');
  for (let i = 0; i < 15; i++) {
    try {
      if (fs.existsSync(hookLogFile)) {
        const txt = fs.readFileSync(hookLogFile, 'utf8');
        if (txt.indexOf('进入战斗') >= 0) {
          console.log('[test-ld] battle scene confirmed at iter ' + i);
          break;
        }
      }
    } catch (e) {}
    await delay(3000);
  }
  await delay(5000);
  await shot('ld-6c-battle-ready.png');

  // 触发 LD_DEBUG 漏洞三折（Ctrl+F2）
  console.log('[test-ld] ===== TRIGGER LD_DEBUG (Ctrl+F2) =====');
  await pressKey(gw, 'F2', 113, true);
  await delay(3000);
  await shot('ld-7-lddebug-on.png');

  // 录制 60 秒实际效果
  for (let i = 0; i < 6; i++) {
    try {
      if (fs.existsSync(hookLogFile)) {
        const txt = fs.readFileSync(hookLogFile, 'utf8');
        const lines = txt.trim().split(/\r?\n/);
        const ldLines = lines.filter(l => l.indexOf('LD_DEBUG') >= 0);
        console.log('[test-ld] hook-log lines=' + lines.length + ' ldLines=' + ldLines.length);
        ldLines.slice(-6).forEach(l => console.log('[test-ld]   LD> ' + l));
      } else {
        console.log('[test-ld] hook-log not found yet');
      }
    } catch (e) { console.log('[test-ld] hook-log read err: ' + e.message); }
    await delay(10000);
  }
  await shot('ld-8-final.png');

  console.log('[test-ld] RECORD_DIR=' + RECORD_DIR);
  console.log('[test-ld] done; keeping window open');
});

app.on('window-all-closed', () => {});
