'use strict';

// electron tools/test-menu-bar.js [--keep-open]
// 窗口底部功能菜单（sheet 页）E2E（不登录账号、不启动任何刷图脚本）：
//   1. 布局：内容区 1000x704（游戏区 1000x560 + 菜单条 144）
//   2. 3 个一级 sheet（基础/刷材料/PK）、刷材料下 6 个子 sheet（星魂/天命兽/轮回莲台/魂器捕捉）
//   3. 基础子页：左侧出战武魂属性 + 右侧普工连击/帧率60 勾选；点勾选 → IPC 走通
//   4. 魂器捕捉子页：指定武魂下拉 + 开始按钮 → IPC catch_config
//   5. SWF 状态回传：帧率60 勾选默认勾上（验证 ExternalInterface 通）
//   6. swf 代理确实改写了 game.html（hook.swf 注入）
// 结果同时写进 report 文件：这台机器上 electron 的 stdout 抓不全，
// 断言失败/卡住时以 %TEMP%\opencode\menu-test-report.txt 为准。
const { app, ipcMain } = require('electron');
const fs = require('fs');
const path = require('path');
const os = require('os');
const assert = require('assert');
const flash = require('../src/flash');
const plugin = flash.resolveFlashPath();
if (!plugin) throw new Error('Flash plugin not found');
app.commandLine.appendSwitch('ppapi-flash-path', plugin);
app.commandLine.appendSwitch('ppapi-flash-version', flash.resolveFlashVersion(plugin));
const resources = require('../src/resource-manager');
const proxy = require('../src/swf-proxy');
const { GameWindow, GameWindowManager, GAME_URL, findByWcId } = require('../src/game-window');
const keepOpen = process.argv.includes('--keep-open');
const manager = new GameWindowManager();
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));

const REPORT = path.join(os.tmpdir(), 'opencode', 'menu-test-report.txt');
function report(msg) {
  try {
    fs.mkdirSync(path.dirname(REPORT), { recursive: true });
    fs.appendFileSync(REPORT, '[' + new Date().toISOString().slice(11, 19) + '] ' + msg + '\n');
  } catch (e) { /* ignore */ }
}
// 注册生产逻辑（与 main.js 同一份），否则测试入口里没人处理 IPC
require('../src/game-menu').register(ipcMain, findByWcId);

// 窗口日志逐行进 report：断言读的是旧文件时也能看出到底走到哪一步
const origLog = GameWindow.prototype.log;
let sawWrapper = false;
let sawMenuCmd = false;
let sawLotusCmd = false;
let sawCatchCmd = false;
GameWindow.prototype.log = function (msg) {
  report('gwlog: ' + String(msg).slice(0, 200));
  if (String(msg).indexOf('wrapper ready') >= 0) sawWrapper = true;
  if (String(msg).indexOf('menu command:') >= 0) sawMenuCmd = true;
  if (String(msg).indexOf('menu command: lotus') >= 0) sawLotusCmd = true;
  if (String(msg).indexOf('menu command: catch_config') >= 0) sawCatchCmd = true;
  origLog.call(this, msg);
};

// executeJavaScript 在页面没加载完时会永远 pending，套个超时
function withTimeout(p, ms, what) {
  return Promise.race([p, delay(ms).then(function () { throw new Error(what + ' 超时 ' + ms + 'ms'); })]);
}
function fail(msg, err) {
  report('FAIL ' + msg + ' :: ' + (err && err.stack ? err.stack : err));
  console.error('[menu-test] FAIL ' + msg);
  app.exit(1);
}
setTimeout(function () { fail('WATCHDOG 120s'); }, 120000);

async function click(wc, x, y) {
  await wc.debugger.sendCommand('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', buttons: 1, clickCount: 1 });
  await delay(80);
  await wc.debugger.sendCommand('Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', buttons: 0, clickCount: 1 });
}

async function clickSel(wc, css) {
  const rect = JSON.parse(await withTimeout(wc.executeJavaScript(
    'JSON.stringify((function(){var e=document.querySelector(' + JSON.stringify(css) + ');if(!e)return null;'
    + 'var r=e.getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2};})())'),
    20000, 'executeJavaScript(' + css + ')'));
  assert(rect && rect.x > 0, '找不到 ' + css);
  await click(wc, Math.round(rect.x), Math.round(rect.y));
  return rect;
}

async function shot(wc, name) {
  const file = path.join(os.tmpdir(), 'opencode', 'menu-' + name + '.png');
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, (await wc.capturePage()).toPNG());
  report('screenshot ' + file);
}

app.whenReady().then(async function () {
  try {
    report('start; report=' + REPORT);
    await resources.init({ userData: app.getPath('userData'), log: function () {} });
    const port = await proxy.start({ resource: resources, log: function () {} });
    report('proxy.start -> ' + port);
    assert(port, 'swf proxy not started');

    const gw = manager.open({ username: 'menutest', uid: '0', cookies: {}, startUrl: GAME_URL });
    gw.win.show();
    gw.win.focus();
    const wc = gw.win.webContents;
    report('window opened, waiting for wrapper');
    const until = Date.now() + 30000;
    while (Date.now() < until && !sawWrapper) await delay(500);
    assert(sawWrapper, 'wrapper 没加载出来（30s 内没有 wrapper ready）');
    wc.debugger.attach('1.3');
    await delay(6000);

    // --- 1/2. 布局 + sheet 结构 -----------------------------------------------
    const info = JSON.parse(await withTimeout(wc.executeJavaScript(
      'JSON.stringify((function () {' +
      '  var gf = document.getElementById("gf").getBoundingClientRect();' +
      '  var bar = document.getElementById("menubar").getBoundingClientRect();' +
      '  return {' +
      '    w: window.innerWidth, h: window.innerHeight,' +
      '    gfW: Math.round(gf.width), gfH: Math.round(gf.height),' +
      '    barH: Math.round(bar.height), barTop: Math.round(bar.top),' +
      '    tabs: document.querySelectorAll(".mtab").length,' +
      '    subs: document.querySelectorAll(".msub").length,' +
      '    btns: document.querySelectorAll(".mbtn").length' +
      '  };' +
      '})())'), 20000, 'executeJavaScript(layout)'));
    report('layout=' + JSON.stringify(info));
    assert.strictEqual(info.w, 1000, '窗口内容宽应为 1000');
    assert.strictEqual(info.h, 704, '内容高应为 704（560 游戏 + 144 菜单条）');
    assert.strictEqual(info.gfH, 560, '游戏区高应为 560（SWF 固定尺寸）');
    assert.strictEqual(info.barH, 144, '菜单条高应为 144');
    assert.strictEqual(info.barTop, 560, '菜单条应紧贴游戏区下方');
    assert.strictEqual(info.tabs, 3, '应有 3 个一级 sheet');
    assert.strictEqual(info.subs, 6, '刷材料应有 6 个子 sheet（含魂器捕捉）');
    assert.strictEqual(info.btns, 2, '应有 2 个通用功能按钮（城池征战/校场PK；日常已改为自定义面板）');
    report('PASS layout + sheet structure');
    await shot(wc, 'layout');

    // --- 2b. 基础子页（左侧出战武魂属性 + 右侧普工连击/帧率60 勾选） ----------
    const basic = JSON.parse(await withTimeout(wc.executeJavaScript(
      'JSON.stringify((function(){var b=document.querySelector(".mpane[data-pane=\\"basic\\"]");'
      + 'var t=document.getElementById("soultitle");var i=document.getElementById("soulinfo");'
      + 'var j=document.getElementById("jchainchk");var f=document.getElementById("fpschk");'
      + 'var left=document.querySelector(".basicleft");var right=document.querySelector(".basicright");'
      + 'return {pane:!!b,left:!!left,right:!!right,title:t?t.textContent:"",info:i?i.textContent:"",jchain:!!j,fps:!!f};})())'),
      20000, 'basic ui'));
    report('basic=' + JSON.stringify(basic));
    assert.strictEqual(basic.pane, true, '基础子页没有显示');
    assert.strictEqual(basic.left, true, '基础页缺少左侧绿色出战武魂属性区');
    assert.strictEqual(basic.right, true, '基础页缺少右侧红色勾选区');
    assert.strictEqual(basic.jchain, true, '基础页缺少普工连击勾选');
    assert.strictEqual(basic.fps, true, '基础页缺少帧率60勾选');
    report('PASS basic panel layout');
    await shot(wc, 'basic');

    // --- 3. 基础页勾选 → IPC --------------------------------------------------
    await clickSel(wc, '#jchainchk');
    await delay(800);
    const last = await withTimeout(wc.executeJavaScript('window.__mytMenuLast || ""'), 20000, 'executeJavaScript(last)');
    report('__mytMenuLast=' + JSON.stringify(last));
    assert(last === 'jchain', '基础页勾选没发出 jchain 命令');
    assert(sawMenuCmd, '窗口日志没有 menu command（IPC 没走通）');
    report('PASS basic checkbox → IPC → game-menu');

    // --- sheet 切换 ------------------------------------------------------------
    await clickSel(wc, '.mtab[data-sheet="farm"]');
    await delay(300);
    let pane = await wc.executeJavaScript('document.querySelector(".mpane[data-pane=\\"farm\\"]").classList.contains("on")');
    assert(pane === true, '点刷材料后 farm 面板没显示');
    await clickSel(wc, '.msub[data-sub="star"]');
    await delay(300);
    pane = await wc.executeJavaScript('document.querySelector(".msubpane[data-subpane=\\"star\\"]").classList.contains("on")');
    assert(pane === true, '点星魂后子面板没显示');
    report('PASS sheet switching');
    await shot(wc, 'farm-star');

    // --- 2c. 星魂子页（自定义面板，仅吃活力果+刷副本次数） --------------------
    const star = JSON.parse(await withTimeout(wc.executeJavaScript(
      'JSON.stringify((function(){var s=document.getElementById("starstart");var l=document.getElementById("starlog");'
      + 'var f=document.getElementById("starfruit");var c=document.getElementById("starcount");'
      + 'return {btn:s?s.textContent:"",log:l?l.textContent:"",fruit:!!f,count:!!c};})())'), 20000, 'star ui'));
    report('star=' + JSON.stringify(star));
    assert.strictEqual(star.btn, '开始', '星魂开始按钮缺失');
    assert.strictEqual(star.fruit, true, '星魂面板缺少吃活力果标记');
    assert.strictEqual(star.count, true, '星魂面板缺少刷副本次数标记');
    assert(star.log.indexOf('未运行') >= 0, '星魂状态没有显示未运行');
    report('PASS star panel layout');

    // --- 2d. 魂器捕捉子页（自定义面板，指定武魂下拉） -------------------------
    await clickSel(wc, '.msub[data-sub="capture"]');
    await delay(400);
    const catchPane = JSON.parse(await withTimeout(wc.executeJavaScript(
      'JSON.stringify((function(){var s=document.getElementById("catchstart");var l=document.getElementById("catchlog");'
      + 'var sel=document.getElementById("catchsoul");'
      + 'var first=sel?sel.options[0]:null;'
      + 'return {btn:s?s.textContent:"",log:l?l.textContent:"",sel:!!sel,opts:sel?sel.options.length:0,'
      + 'firstVal:first?first.value:"",firstText:first?first.textContent:""};})())'),
      20000, 'catch ui'));
    report('catch=' + JSON.stringify(catchPane));
    assert.strictEqual(catchPane.btn, '开始', '魂器捕捉开始按钮缺失');
    assert(catchPane.sel, '魂器捕捉缺少指定武魂下拉框');
    assert.strictEqual(catchPane.firstVal, '0', '魂器捕捉第一项应为占位（不再自动选魂）');
    assert(catchPane.firstText.indexOf('请选择武魂') >= 0, '魂器捕捉第一项应为"请选择武魂"占位');
    assert(catchPane.opts >= 1, '魂器捕捉下拉框没有选项');
    // 若已拉到武魂列表，选第一个真实武魂再点开始；否则点开始应只提示、不发命令
    let realSouls = catchPane.opts - 1;
    if (realSouls > 0) {
      await withTimeout(wc.executeJavaScript(
        '(function(){var sel=document.getElementById("catchsoul");if(sel&&sel.options.length>1){sel.selectedIndex=1;return sel.options[1].value;}return "";})()'),
        20000, 'select catch soul');
    }
    await clickSel(wc, '#catchstart');
    await delay(1000);
    if (realSouls > 0) {
      assert(sawCatchCmd, '魂器捕捉按钮没有发出 catch_config 命令');
    } else {
      assert(!sawCatchCmd, '未选武魂时魂器捕捉不应发 catch_config（应提示选择）');
    }
    report('PASS capture panel + command' + (realSouls > 0 ? '' : ' (no souls, placeholder blocked)'));
    await shot(wc, 'farm-capture');

    // --- 3b. 轮回莲台子页（自定义面板） ---------------------------------------
    await clickSel(wc, '.msub[data-sub="lotus"]');
    await delay(300);
    const lotus = JSON.parse(await withTimeout(wc.executeJavaScript(
      'JSON.stringify((function(){var s=document.getElementById("lotusstart");var l=document.getElementById("lotuslog");'
      + 'return {btn:s?s.textContent:"",log:l?l.textContent:""};})())'), 20000, 'lotus ui'));
    report('lotus=' + JSON.stringify(lotus));
    assert.strictEqual(lotus.btn, '开始', '轮回莲台开始按钮缺失');
    assert(lotus.log.indexOf('220层') >= 0, '轮回莲台状态没有显示 220 层');
    await clickSel(wc, '#lotusstart');
    await delay(1000);
    assert(sawLotusCmd, '轮回莲台按钮没有发出 lotus 命令');
    report('PASS lotus panel + command');
    await shot(wc, 'farm-lotus');

    // --- 4. SWF 状态回传（ExternalInterface）----------------------------------
    let fpsChecked = false;
    for (let i = 0; i < 12; i++) {
      fpsChecked = await withTimeout(wc.executeJavaScript(
        '(document.getElementById("fpschk")||{}).checked === true'), 20000, 'fps checked');
      if (fpsChecked) break;
      await delay(700);
    }
    report('fps checkbox checked=' + fpsChecked);
    assert(fpsChecked, 'SWF 状态没回传（帧率60 勾选未勾上），ExternalInterface 可能不通');
    report('PASS ExternalInterface state');

    // --- 5. hook.swf 注入 --------------------------------------------------------
    const stats = proxy.getStats();
    report('proxy stats=' + JSON.stringify(stats));
    assert(stats.htmlRewrite > 0, 'game.html 没被改写成 hook.swf');
    report('PASS hook.swf injected');

    report('ALL PASS' + (keepOpen ? ' (window left open)' : ''));
    wc.debugger.detach();
    if (!keepOpen) app.quit();
  } catch (e) {
    fail('exception', e);
  }
});

app.on('window-all-closed', function () { app.quit(); });
