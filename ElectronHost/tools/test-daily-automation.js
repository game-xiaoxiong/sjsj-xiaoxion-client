'use strict';

// E2E: daily select-all controls, bottom action visibility, and game->launcher session probe.
const { app, ipcMain } = require('electron');
const fs = require('fs');
const os = require('os');
const path = require('path');
const assert = require('assert');
const flash = require('../src/flash');
const plugin = flash.resolveFlashPath();
if (!plugin) throw new Error('Flash plugin not found');
app.commandLine.appendSwitch('ppapi-flash-path', plugin);
app.commandLine.appendSwitch('ppapi-flash-version', flash.resolveFlashVersion(plugin));

const resources = require('../src/resource-manager');
const proxy = require('../src/swf-proxy');
const { GameWindowManager, GAME_URL, findByWcId } = require('../src/game-window');
const tempUserData = path.join(os.tmpdir(), 'maiyatang-daily-e2e-' + process.pid);
app.setPath('userData', tempUserData);
const manager = new GameWindowManager();
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
require('../src/game-menu').register(ipcMain, findByWcId);

app.whenReady().then(async function () {
  try {
    await resources.init({ userData: app.getPath('userData'), log: function () {} });
    await proxy.start({ log: function () {} });
    proxy.setSessionProviders(function () {
      return {
        theme: 'current',
        answerer: { aiAssist: true, vectorStorePath: path.join(tempUserData, 'vector-db') },
        agents: { pk: true, quiz: true, dungeon: true },
        activeModelId: '',
        models: []
      };
    }, function () { return null; });

    const gw = manager.open({
      username: 'daily-ui-test',
      uid: '0',
      cookies: {},
      startUrl: GAME_URL
    });
    const wc = gw.win.webContents;
    let ready = false;
    const until = Date.now() + 45000;
    while (Date.now() < until) {
      try {
        ready = await wc.executeJavaScript('!!document.getElementById("menubar")');
        if (ready) break;
      } catch (_) {}
      await delay(500);
    }
    assert.ok(ready, 'wrapper menu did not load');
    await delay(6500);
    const otherSheet = JSON.parse(await wc.executeJavaScript(
      'JSON.stringify((function(){var t=[].map.call(document.querySelectorAll(".mtab"),function(e){return e.getAttribute("data-sheet")});' +
      'document.querySelector(".mtab[data-sheet=\\"other\\"]").click();' +
      'return {tabs:t,commands:[].map.call(document.querySelectorAll(".mpane[data-pane=\\"other\\"] .mbtn"),' +
      'function(e){return e.getAttribute("data-cmd")})};})())'
    ));
    assert.deepStrictEqual(otherSheet.tabs, ['basic', 'farm', 'pk', 'other']);
    assert.deepStrictEqual(otherSheet.commands, ['bonfire_test', 'catchcat_test']);
    await wc.executeJavaScript(
      'document.querySelector(".mtab[data-sheet=\\"farm\\"]").click();' +
      'document.querySelector(".msub[data-sub=\\"daily\\"]").click();' +
      'document.querySelector(".dropbtn[data-drop=\\"dung\\"]").click();'
    );

    const initial = JSON.parse(await wc.executeJavaScript(
      'JSON.stringify((function(){var b=document.getElementById("dailystart");var r=b.getBoundingClientRect();' +
      'return {all:!!document.getElementById("dungselectall"),checked:document.getElementById("dungselectall").checked,' +
      'items:document.querySelectorAll("#dungdrop input[data-item]:checked").length,' +
      'btnVisible:r.bottom<=innerHeight,btnText:b.textContent,' +
      'controller:document.getElementById("controllerstatus").textContent,' +
      'otherStatus:document.getElementById("otherstatus").textContent};})())'
    ));
    assert.strictEqual(initial.all, true);
    assert.strictEqual(initial.checked, true);
    assert.strictEqual(initial.items, 12);
    assert.strictEqual(initial.btnVisible, true);
    assert.ok(initial.controller.indexOf('已连接') >= 0, 'game frame should report launcher session online');
    assert.ok(initial.otherStatus.indexOf('客户端主控桥接已就绪') >= 0,
      'Flash Hook should confirm the JS agent bridge is callable');

    const toggles = JSON.parse(await wc.executeJavaScript(
      'JSON.stringify((function(){var all=document.getElementById("dungselectall");all.click();' +
      'var zero=document.querySelectorAll("#dungdrop input[data-item]:checked").length;' +
      'all.click();var full=document.querySelectorAll("#dungdrop input[data-item]:checked").length;' +
      'document.querySelector("#dungdrop input[data-item=\\"122902\\"]").click();' +
      'return {zero:zero,full:full,globalIndeterminate:all.indeterminate,' +
      'groupIndeterminate:document.querySelector("#dailydgflat input[data-group=\\"0\\"]").indeterminate};})())'
    ));
    assert.strictEqual(toggles.zero, 0);
    assert.strictEqual(toggles.full, 12);
    assert.strictEqual(toggles.globalIndeterminate, true);
    assert.strictEqual(toggles.groupIndeterminate, true);
    console.log('[daily-automation-test] OK ' + JSON.stringify({ initial: initial, toggles: toggles }));
  } catch (error) {
    console.error('[daily-automation-test] FAIL ' + (error.stack || error));
    app.exit(1);
    return;
  } finally {
    proxy.stop();
    try { fs.rmSync(tempUserData, { recursive: true, force: true }); } catch (_) {}
  }
  app.quit();
});
