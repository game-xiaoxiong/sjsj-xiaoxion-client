'use strict';

// electron tools/test-frame-rate.js --user <saved account> [--keep-open]
// Password comes from the existing account store or MYT_TEST_PASSWORD.
// Verify default 60 FPS, F10 four-step cycling, F12 help, F9 collection,
// and F5/F6 status lifecycle without starting a dungeon or consuming a capture.
// This does not start farming, combat or other game automation.
const { app } = require('electron');
const fs = require('fs');
const path = require('path');
const os = require('os');
const assert = require('assert');
const flash = require('../src/flash');
const plugin = flash.resolveFlashPath();
if (!plugin) throw new Error('Flash plugin not found');
app.commandLine.appendSwitch('ppapi-flash-path', plugin);
app.commandLine.appendSwitch('ppapi-flash-version', flash.resolveFlashVersion(plugin));
const login = require('../src/login-service');
const resources = require('../src/resource-manager');
const proxy = require('../src/swf-proxy');
const { GameWindowManager } = require('../src/game-window');
const keepOpen = process.argv.includes('--keep-open');
const userIndex = process.argv.indexOf('--user');
const username = userIndex >= 0 ? process.argv[userIndex + 1] : process.env.MYT_TEST_USERNAME;
const manager = new GameWindowManager();
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
let hookLog;

async function click(wc, x, y) {
  await wc.debugger.sendCommand('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', buttons: 1, clickCount: 1 });
  await delay(100);
  await wc.debugger.sendCommand('Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', buttons: 0, clickCount: 1 });
}

async function press(wc, key, repeat = false) {
  const keyCode = 111 + Number(key.slice(1));
  await wc.debugger.sendCommand('Input.dispatchKeyEvent', { type: 'rawKeyDown', key, code: key, windowsVirtualKeyCode: keyCode });
  if (repeat) {
    await wc.debugger.sendCommand('Input.dispatchKeyEvent', { type: 'rawKeyDown', key, code: key, windowsVirtualKeyCode: keyCode, autoRepeat: true });
  }
  await delay(100);
  await wc.debugger.sendCommand('Input.dispatchKeyEvent', { type: 'keyUp', key, code: key, windowsVirtualKeyCode: keyCode });
}

async function shot(wc, name) {
  const file = path.join(os.tmpdir(), 'opencode', 'fps-' + name + '.png');
  fs.writeFileSync(file, (await wc.capturePage()).toPNG());
  console.log('[fps-test] screenshot=' + file);
}

async function waitLog(pattern, timeout = 15000, offset = 0) {
  const until = Date.now() + timeout;
  while (Date.now() < until) {
    const text = fs.existsSync(hookLog) ? fs.readFileSync(hookLog, 'utf8') : '';
    const match = text.slice(offset).match(pattern);
    if (match) return match;
    await delay(250);
  }
  throw new Error('Timed out waiting for ' + pattern);
}

app.whenReady().then(async () => {
  assert(username, 'Specify --user or MYT_TEST_USERNAME');
  let password = process.env.MYT_TEST_PASSWORD;
  if (!password) {
    const stores = [path.join(process.env.APPDATA, '小熊酱登录器', 'accounts.json'), path.join(__dirname, '..', 'resources', 'accounts.json')];
    for (const file of stores) {
      if (!fs.existsSync(file)) continue;
      const account = JSON.parse(fs.readFileSync(file, 'utf8')).find(a => a.Username === username);
      if (account) { password = account.Password; break; }
    }
  }
  assert(password, 'Account not saved; supply MYT_TEST_PASSWORD');
  await resources.init({ userData: app.getPath('userData'), log: () => {} });
  const port = await proxy.start({ resource: resources, log: () => {} });
  hookLog = path.join(__dirname, '..', 'src', 'hook', 'dist', 'hook-log-' + port + '.txt');
  console.log('[fps-test] plugin=' + plugin + ' hookLog=' + hookLog);
  const result = await login.invokePtlogin(username, password);
  password = null;
  assert(result.ok, result.needCaptcha ? 'Login requires captcha' : (result.error || 'Login failed'));
  console.log('[fps-test] login successful');
  const gw = manager.open({ username, uid: username, cookies: result.cookies });
  gw.win.show();
  gw.win.focus();
  const wc = gw.win.webContents;
  wc.debugger.attach('1.3');
  await delay(12000);
  await shot(wc, 'login-state');
  const sample = await waitLog(/\[帧率采样\] target=60 stage=([\d.]+) actual=([\d.]+)/, 60000);
  assert.strictEqual(Number(sample[1]), 60);
  assert(Number(sample[2]) > 0, 'No ENTER_FRAME samples');
  console.log('[fps-test] PASS automatic 60 FPS: ' + sample[0]);
  await delay(5000);
  let text = fs.readFileSync(hookLog, 'utf8');
  assert(text.includes('[后台学习] 默认关闭'), 'Missing disabled-by-default status');
  assert(!/F9采集已开始|等待本地TCP|已确认保存|远航采集/.test(text), 'Collection started without F9');
  console.log('[fps-test] PASS no collection before F9');
  await shot(wc, 'auto60-default-off');
  // Click the neutral top edge to give Flash keyboard focus without acting in-game.
  await click(wc, 900, 15);
  for (const target of [120, 180, 30, 60]) {
    const offset = fs.readFileSync(hookLog, 'utf8').length;
    await press(wc, 'F10', true);
    await waitLog(new RegExp('\\[帧率切换\\] target=' + target), 15000, offset);
    const immediate = fs.readFileSync(hookLog, 'utf8').slice(offset);
    assert.strictEqual((immediate.match(/\[帧率切换\]/g) || []).length, 1, 'Held F10 cycled repeatedly');
    const measured = await waitLog(new RegExp('\\[帧率采样\\] target=' + target + ' stage=([\\d.]+) actual=([\\d.]+)'), 15000, offset);
    assert.strictEqual(Number(measured[1]), target);
    assert(Number(measured[2]) > 0);
    console.log('[fps-test] PASS F10: ' + measured[0]);
    await shot(wc, 'toggle-' + target);
  }
  text = fs.readFileSync(hookLog, 'utf8');
  await press(wc, 'F12', true);
  await delay(500);
  await shot(wc, 'help-categories');
  await press(wc, 'F12');
  let offset = fs.readFileSync(hookLog, 'utf8').length;
  await press(wc, 'F6', true);
  await waitLog(/\[一键PK\] 已开启/, 15000, offset);
  await shot(wc, 'pk-unified-status');
  offset = fs.readFileSync(hookLog, 'utf8').length;
  await press(wc, 'F6');
  await waitLog(/\[脚本提示\] 已关闭/, 15000, offset);
  console.log('[fps-test] PASS F6 PK start/stop and immediate status dismissal');
  // F5's initial state only synchronizes data for 1500ms. Stop it immediately,
  // before the controller opens a capture round or consumes player resources.
  offset = fs.readFileSync(hookLog, 'utf8').length;
  await press(wc, 'F5', true);
  await press(wc, 'F5');
  await waitLog(/魂器捕捉已开启/, 15000, offset);
  await waitLog(/魂器捕捉已停止：手动关闭/, 15000, offset);
  await waitLog(/\[脚本提示\] 已关闭/, 15000, offset);
  console.log('[fps-test] PASS F5 capture start/stop and immediate status dismissal');
  await shot(wc, 'scripts-stopped-no-status');
  await press(wc, 'F9', true);
  await waitLog(/\[后台学习\] F9采集已开始/);
  await delay(1000);
  text = fs.readFileSync(hookLog, 'utf8');
  assert.strictEqual((text.match(/F9采集已开始/g) || []).length, 1, 'Held F9 toggled repeatedly');
  assert(!/停止采集/.test(text), 'Held F9 stopped collection');
  console.log('[fps-test] PASS F9 starts collection once');
  await shot(wc, 'f9-without-learning-banner');
  await press(wc, 'F9');
  await waitLog(/停止采集：用户按 F9/);
  await delay(2000);
  text = fs.readFileSync(hookLog, 'utf8');
  assert.strictEqual((text.match(/F9采集已开始/g) || []).length, 1, 'Collection auto-restarted after stopping');
  console.log('[fps-test] PASS F9 stops collection without auto-restart');
  await shot(wc, 'auto60-after-f9-stop');
  wc.debugger.detach();
  console.log('[fps-test] ALL PASS' + (keepOpen ? '; window left open at automatic 60 FPS, collection stopped' : ''));
  if (!keepOpen) app.quit();
}).catch(error => {
  console.error('[fps-test] FAIL ' + error.message);
  if (!keepOpen) app.exit(1);
});

app.on('window-all-closed', () => app.quit());
