'use strict';
// 独立刷图入口：ptlogin → 打开游戏 → 自动选服/进游戏 → 开脚本 → 轮询 hook 日志
// 点击用 sendInputEvent（webContents 内容坐标 1000x560），不依赖屏幕坐标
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
  console.log('[test-farm] flash plugin: ' + flashPath + (flashVersion ? ' (v' + flashVersion + ')' : ''));
} else {
  console.log('[test-farm] flash plugin NOT FOUND');
}

const loginService = require('./src/login-service');
const resourceManager = require('./src/resource-manager');
const swfProxy = require('./src/swf-proxy');
const { GameWindowManager } = require('./src/game-window');
const logger = require('./src/logger');
const localLearning = require('./src/local-learning');

// 从账号列表取号（%APPDATA%\小熊酱登录器\accounts.json），命令行可指定序号
// 注意：app.getPath('userData') 需在 app ready 后调用，故用固定 APPDATA 路径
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
          console.log('[test-farm] loaded accounts from ' + p + ' count=' + arr.length);
          return arr;
        }
      }
    } catch (e) {
      console.log('[test-farm] loadAccounts err ' + p + ': ' + e.message);
    }
  }
  console.log('[test-farm] loadAccounts: none found, using fallback');
  return [];
}

const ACCOUNTS = loadAccounts();
// electron test-farm.js --acc N  指定序号；默认找用户指定的测试号
let ACC_INDEX = -1;
{
  const i = process.argv.indexOf('--acc');
  if (i >= 0 && process.argv[i + 1]) ACC_INDEX = parseInt(process.argv[i + 1], 10);
}
if (!(ACC_INDEX >= 0 && ACC_INDEX < ACCOUNTS.length)) {
  // 默认优先找 135343597989，再找 1721536358
  ACC_INDEX = ACCOUNTS.findIndex(a => a && a.Username === '135343597989');
  if (ACC_INDEX < 0) ACC_INDEX = ACCOUNTS.findIndex(a => a && a.Username === '1721536358');
  if (ACC_INDEX < 0) ACC_INDEX = 0;
}
const userArg = process.argv.indexOf('--user');
if (userArg >= 0) {
  const chosen = ACCOUNTS.findIndex(a => a && a.Username === process.argv[userArg + 1]);
  if (chosen < 0) throw new Error('Requested test account is not saved');
  ACC_INDEX = chosen;
}
const ACCOUNT = ACCOUNTS[ACC_INDEX] || null;
const USERNAME = ACCOUNT ? ACCOUNT.Username : '135343597989';
const PASSWORD = ACCOUNT ? ACCOUNT.Password : '18261487135Wei';
console.log('[test-farm] using account[' + ACC_INDEX + '] user=' + USERNAME
  + ' note=' + (ACCOUNT && ACCOUNT.Note ? ACCOUNT.Note : '?'));

function delay(ms) { return new Promise(r => setTimeout(r, ms)); }

async function clickAt(gw, x, y) {
  const wc = gw.win.webContents;
  // 优先用 CDP Input.dispatchMouseEvent（Flash PPAPI 更可靠）
  try {
    if (!gw._cdpOn) {
      await wc.debugger.attach('1.3');
      gw._cdpOn = true;
    }
    await wc.debugger.sendCommand('Input.dispatchMouseEvent', {
      type: 'mouseMoved', x, y, button: 'none', clickCount: 0
    });
    await delay(120);
    await wc.debugger.sendCommand('Input.dispatchMouseEvent', {
      type: 'mousePressed', x, y, button: 'left', clickCount: 1, buttons: 1
    });
    await delay(80);
    await wc.debugger.sendCommand('Input.dispatchMouseEvent', {
      type: 'mouseReleased', x, y, button: 'left', clickCount: 1, buttons: 0
    });
    console.log('[test-farm] cdp-click ' + x + ',' + y);
    return;
  } catch (e) {
    // fallback sendInputEvent
  }
  wc.sendInputEvent({ type: 'mouseMove', x, y });
  await delay(300);
  wc.sendInputEvent({ type: 'mouseDown', x, y, button: 'left', clickCount: 1 });
  await delay(100);
  wc.sendInputEvent({ type: 'mouseUp', x, y, button: 'left', clickCount: 1 });
  console.log('[test-farm] input-click ' + x + ',' + y);
}

// 在给定区域内扫点点击，命中即返回 true（需配合截图判断）
async function clickScan(gw, points) {
  for (const [x, y] of points) {
    await clickAt(gw, x, y);
    await delay(800);
  }
}

async function pressStoryF2(gw) {
  const wc = gw.win.webContents;
  wc.sendInputEvent({ type: 'keyDown', keyCode: 'F2' });
  await delay(60);
  wc.sendInputEvent({ type: 'keyUp', keyCode: 'F2' });
  console.log('[test-farm] sent F2');
}

async function pressF3(gw) {
  const wc = gw.win.webContents;
  const key = 'F3';
  const keyCode = 114;
  // CDP 按键（Flash PPAPI 对 sendInputEvent 键事件经常不响应）
  try {
    if (!gw._cdpOn) {
      await wc.debugger.attach('1.3');
      gw._cdpOn = true;
    }
    await wc.debugger.sendCommand('Input.dispatchKeyEvent', {
      type: 'rawKeyDown', windowsVirtualKeyCode: keyCode, code: key, key: key
    });
    await delay(80);
    await wc.debugger.sendCommand('Input.dispatchKeyEvent', {
      type: 'keyUp', windowsVirtualKeyCode: keyCode, code: key, key: key
    });
    console.log('[test-farm] cdp ' + key);
    return;
  } catch (e) {
    console.log('[test-farm] cdp F3 failed: ' + e.message);
  }
  wc.sendInputEvent({ type: 'keyDown', keyCode: key });
  await delay(80);
  wc.sendInputEvent({ type: 'keyUp', keyCode: key });
  console.log('[test-farm] input ' + key);
}

const manager = new GameWindowManager();

app.whenReady().then(async () => {
  await localLearning.ensureStarted({log: m => console.log(m),
    logFile: logger.tmpFile('maiyatang_local_learning.log')});
  console.log('[test-farm] init resource manager...');
  try {
    await resourceManager.init({
      userData: app.getPath('userData'),
      log: m => logger.append('test-login.log', m)
    });
  } catch (e) {
    console.log('[test-farm] resource init failed: ' + e.message);
  }

  let proxyPort = 0;
  try {
    proxyPort = await swfProxy.start({
      resource: resourceManager,
      log: m => logger.append('test-login.log', m)
    });
  } catch (e) {
    console.log('[test-farm] proxy failed: ' + e.message);
    swfProxy.stop();
  }
  const hookLogFile = path.join(__dirname, 'src', 'hook', 'dist', 'hook-log-' + proxyPort + '.txt');
  console.log('[test-farm] proxy port=' + proxyPort + ' hookLog=' + hookLogFile);

  console.log('[test-farm] ptlogin user=' + USERNAME + ' accIndex=' + ACC_INDEX + '/' + ACCOUNTS.length);
  let result;
  try {
    result = await loginService.invokePtlogin(USERNAME, PASSWORD);
  } catch (e) {
    console.log('[test-farm] ptlogin threw: ' + e.message);
    app.quit();
    return;
  }
  console.log('[test-farm] ptlogin ok=' + result.ok +
    (result.needCaptcha ? ' needCaptcha=true' : '') +
    (result.error ? ' error=' + result.error : ''));
  if (!result.ok) {
    await delay(2000);
    app.quit();
    return;
  }

  const gw = manager.open({ username: USERNAME, uid: USERNAME, cookies: result.cookies });
  console.log('[test-farm] game window opened, log=' + gw.logFile);

  // 置前并聚焦，否则合成点击可能不送达 Flash
  try {
    gw.win.show();
    gw.win.focus();
    gw.win.setAlwaysOnTop(true);
  } catch (e) {}

  // 尽早挂 CDP debugger（后续点击/按键都走它）
  try {
    await gw.win.webContents.debugger.attach('1.3');
    gw._cdpOn = true;
    console.log('[test-farm] CDP attached');
  } catch (e) {
    console.log('[test-farm] CDP attach failed: ' + e.message);
  }

  function dumpRect() {
    try {
      const b = gw.win.getBounds();
      console.log('[test-farm] WINDOW_RECT ' + JSON.stringify(b));
    } catch (e) {}
  }
  setInterval(dumpRect, 15000);

  async function shot(name) {
    try {
      const img = await gw.win.webContents.capturePage();
      const f = path.join(require('os').tmpdir(), name);
      require('fs').writeFileSync(f, img.toPNG());
      console.log('[test-farm] screenshot -> ' + f);
    } catch (e) {
      console.log('[test-farm] screenshot failed: ' + e.message);
    }
  }

  console.log('[test-farm] waiting 40s for Flash load...');
  await delay(40000);
  await shot('tf-1-loaded.png');

  try { gw.win.focus(); } catch (e) {}
  await delay(500);

  // 不要点 (500,411)：选服界面上那是服务器列表，会取消选中！
  // 断线重连弹窗的确定按钮约在 (500,411)，但没弹窗时点列表区很危险。
  // 先直接尝试点 GO；若失败再点角落无害区域重试。

  // 选服：上次登录服（9 主公快跑5）默认绿框 → 直接点 GO
  await clickAt(gw, 634, 501);
  await delay(10000);
  await shot('tf-2-after-go.png');

  // 角色选择/进入游戏：扫点（空点无害）
  await clickScan(gw, [[500, 400], [620, 430], [500, 450], [550, 420]]);
  await delay(5000);
  await shot('tf-3-enter1.png');
  await clickScan(gw, [[500, 430], [600, 440]]);
  await delay(5000);
  await shot('tf-5-ingame.png');

  // 开启日常副本脚本（F3）
  await pressF3(gw);
  await delay(8000);
  await shot('tf-6-script.png');

  // 轮询 hook 日志，确认脚本活动（延长到约10分钟，覆盖多副本流程）
  for (let i = 0; i < 60; i++) {
    try {
      if (fs.existsSync(hookLogFile)) {
        const txt = fs.readFileSync(hookLogFile, 'utf8');
        const lines = txt.trim().split(/\r?\n/);
        console.log('[test-farm] hook-log lines=' + lines.length);
        lines.slice(-8).forEach(l => console.log('[test-farm]   ' + l));
        if (i % 10 === 0) await shot('tf-run-' + i + '.png');
      } else {
        console.log('[test-farm] hook-log not found yet');
      }
    } catch (e) {
      console.log('[test-farm] hook-log read err: ' + e.message);
    }
    await delay(10000);
  }

  console.log('[test-farm] game log: ' + gw.logFile);
  console.log('[test-farm] keeping window open');
});

app.on('window-all-closed', () => {});
