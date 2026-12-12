'use strict';
// 独立测试入口：ptlogin → 打开游戏 → 自动点击选服/重连 → 保持运行
const { app } = require('electron');
const path = require('path');

const flash = require('./src/flash');
const flashPath = flash.resolveFlashPath();
if (flashPath) {
  app.commandLine.appendSwitch('ppapi-flash-path', flashPath);
  const flashVersion = flash.resolveFlashVersion(flashPath);
  if (flashVersion) app.commandLine.appendSwitch('ppapi-flash-version', flashVersion);
  // 抑制 Flash Player 本地存储权限弹窗
  app.commandLine.appendSwitch('allow-file-access-from-files');
  app.commandLine.appendSwitch('allow-running-insecure-content');
  console.log('[test-login] flash plugin: ' + flashPath + (flashVersion ? ' (v' + flashVersion + ')' : ''));
} else {
  console.log('[test-login] flash plugin NOT FOUND');
}

const loginService = require('./src/login-service');
const resourceManager = require('./src/resource-manager');
const swfProxy = require('./src/swf-proxy');
const { GameWindowManager } = require('./src/game-window');
const logger = require('./src/logger');

const USERNAME = '40019230082810';
const PASSWORD = '18261487135Wei';

function delay(ms) { return new Promise(r => setTimeout(r, ms)); }

async function clickAt(gw, x, y) {
  const wc = gw.win.webContents;
  wc.sendInputEvent({ type: 'mouseMove', x, y });
  await delay(200);
  wc.sendInputEvent({ type: 'mouseDown', x, y, button: 'left', clickCount: 1 });
  await delay(80);
  wc.sendInputEvent({ type: 'mouseUp', x, y, button: 'left', clickCount: 1 });
  console.log('[test-login] click ' + x + ',' + y);
}

const manager = new GameWindowManager();

app.whenReady().then(async () => {
  console.log('[test-login] init resource manager...');
  try {
    await resourceManager.init({
      userData: app.getPath('userData'),
      log: m => logger.append('test-login.log', m)
    });
  } catch (e) {
    console.log('[test-login] resource init failed: ' + e.message);
  }

  try {
    await swfProxy.start({
      resource: resourceManager,
      log: m => logger.append('test-login.log', m)
    });
  } catch (e) {
    console.log('[test-login] proxy failed: ' + e.message);
    swfProxy.stop();
  }

  console.log('[test-login] ptlogin user=' + USERNAME);
  let result;
  try {
    result = await loginService.invokePtlogin(USERNAME, PASSWORD);
  } catch (e) {
    console.log('[test-login] ptlogin threw: ' + e.message);
    app.quit();
    return;
  }
  console.log('[test-login] ptlogin ok=' + result.ok +
    (result.needCaptcha ? ' needCaptcha=true' : '') +
    (result.error ? ' error=' + result.error : ''));
  if (result.needCaptcha) {
    console.log('[test-login] captcha required');
  }
  if (!result.ok) {
    await delay(2000);
    app.quit();
    return;
  }

  const gw = manager.open({ username: USERNAME, uid: USERNAME, cookies: result.cookies });
  console.log('[test-login] game window opened, log=' + gw.logFile);

  // 暴露窗口位置供外部点击
  function dumpRect() {
    try {
      const b = gw.win.getBounds();
      console.log('[test-login] WINDOW_RECT ' + JSON.stringify(b));
    } catch (e) {}
  }
  setInterval(dumpRect, 5000);
  setTimeout(dumpRect, 1000);

  // 等待 Flash 加载
  console.log('[test-login] waiting 35s for Flash load...');
  await delay(35000);

  // 尝试截图
  async function shot(name) {
    try {
      const img = await gw.win.webContents.capturePage();
      const f = path.join(require('os').tmpdir(), name);
      require('fs').writeFileSync(f, img.toPNG());
      console.log('[test-login] screenshot -> ' + f);
    } catch (e) {
      console.log('[test-login] screenshot failed: ' + e.message);
    }
  }
  await shot('tl-1-loaded.png');

  // 自动点击：选服界面 → 点第一个服务器 (content 1000x560, 服务器列表左上区域)
  console.log('[test-login] clicking server...');
  await clickAt(gw, 180, 130);
  await delay(5000);
  await shot('tl-2-server.png');

  // 可能出现断线重连弹窗 → 点确定 (content 中心偏下)
  console.log('[test-login] clicking reconnect confirm...');
  await clickAt(gw, 500, 400);
  await delay(5000);
  await shot('tl-3-reconnect.png');

  // 再点一次服务器
  await clickAt(gw, 180, 130);
  await delay(8000);
  await shot('tl-4-after.png');

  // 可能出现角色选择/进入游戏按钮 → 尝试点击中心
  await clickAt(gw, 500, 350);
  await delay(5000);
  await shot('tl-5-enter.png');

  // 继续等待游戏完全加载
  console.log('[test-login] waiting 30s for full game load...');
  await delay(30000);
  await shot('tl-6-game.png');

  console.log('[test-login] game log: ' + gw.logFile);
  console.log('[test-login] keeping window open');
});

app.on('window-all-closed', () => {});
