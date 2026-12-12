'use strict';
// 极简诊断：开窗口 → 切到刷材料/天命兽 → 截图 + 读控件 → 退出
const { app, ipcMain } = require('electron');
ipcMain && (ipcMain.on('game-probe', (e, d) => log('probe[' + (d && d.tag) + ']: ' + String(d && d.json).slice(0, 200))));
const fs = require('fs');
const path = require('path');
const os = require('os');
const flash = require('../src/flash');
const plugin = flash.resolveFlashPath();
if (!plugin) throw new Error('Flash plugin not found');
app.commandLine.appendSwitch('ppapi-flash-path', plugin);
app.commandLine.appendSwitch('ppapi-flash-version', flash.resolveFlashVersion(plugin));
const resources = require('../src/resource-manager');
const proxy = require('../src/swf-proxy');
const { GameWindowManager, GAME_URL, findByWcId } = require('../src/game-window');
require('../src/game-menu').register(ipcMain, findByWcId);
const manager = new GameWindowManager();
const delay = ms => new Promise(r => setTimeout(r, ms));
const OUT = path.join(os.tmpdir(), 'opencode', 'diag-tm.txt');
function log(s) { fs.mkdirSync(path.dirname(OUT), { recursive: true }); fs.appendFileSync(OUT, s + '\n'); }
function withTimeout(p, ms, what) {
  return Promise.race([p, delay(ms).then(() => { throw new Error(what + ' timeout'); })]);
}
setTimeout(() => { log('WATCHDOG'); app.exit(1); }, 60000);
app.whenReady().then(async () => {
  await resources.init({ userData: app.getPath('userData'), log() {} });
  await proxy.start({ resource: resources, log() {} });
  const gw = manager.open({ username: 'diag', uid: '0', cookies: {}, startUrl: GAME_URL });
  gw.win.show();
  const wc = gw.win.webContents;
  await delay(14000);
  const r = await withTimeout(wc.executeJavaScript(
    '(function(){'
    + 'var farm=document.querySelector(".mtab[data-sheet=\\"farm\\"]");if(farm)farm.click();'
    + 'var tm=document.querySelector(".msub[data-sub=\\"tm\\"]");if(tm)tm.click();'
    + 'var sel=document.getElementById("tmdung");'
    + 'return "opts=" + (sel?sel.options.length:-1)'
    + ' + " first=" + (sel&&sel.options[1]?sel.options[1].textContent:"")'
    + ' + " last=" + (sel&&sel.options.length>1?sel.options[sel.options.length-1].textContent:"");})()'),
    15000, 'tm panel');
  log('panel=' + r);
  await delay(500);
  try {
    const png = await withTimeout(wc.capturePage(), 15000, 'capturePage');
    fs.mkdirSync(path.join(os.tmpdir(), 'opencode'), { recursive: true });
    fs.writeFileSync(path.join(os.tmpdir(), 'opencode', 'diag-tm.png'), png.toPNG());
    log('screenshot saved');
  } catch (e) { log('screenshot failed ' + e.message); }
  // 点开始，看发出的 opts
  await withTimeout(wc.executeJavaScript(
    '(function(){var b=document.getElementById("tmstart");if(b)b.click();'
    + 'return window.__mytMenuLast||"(none)";})()'), 15000, 'tm click');
  await delay(1500);
  log('hint=' + String(await withTimeout(wc.executeJavaScript(
    '(function(){var e=document.getElementById("mythint");'
    + 'return e ? e.style.display + "|" + e.textContent : "none";})()'), 15000, 'hint')));
  const all = fs.existsSync(gw.logFile) ? fs.readFileSync(gw.logFile, 'utf8') : '';
  all.split('\n').filter(l => /menu command: tm_config|menu-diag.*tm_config/.test(l)).forEach(l => log(l.slice(0, 300)));
  app.quit();
}).catch(e => { log('ERR ' + (e && e.stack ? e.stack : e)); app.exit(1); });
app.on('window-all-closed', () => app.quit());
