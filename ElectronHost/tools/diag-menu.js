'use strict';
// 极简诊断：开窗口 → JS 点"帮助" → 打印 menu-diag 日志 → 退出
const { app, ipcMain } = require('electron');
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
ipcMain.on('game-probe', (e, d) => log('probe[' + (d && d.tag) + ']: ' + (d && d.json)));
const manager = new GameWindowManager();
const delay = ms => new Promise(r => setTimeout(r, ms));
const OUT = path.join(os.tmpdir(), 'opencode', 'diag-menu.txt');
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
  log('window opened');
  await delay(14000);
  log('waited');
  const r = await withTimeout(wc.executeJavaScript(
    '(function(){var t=document.querySelector(".mtab[data-sheet=\\"farm\\"]");if(t)t.click();'
    + 'var e=document.getElementById("dailystart");'
    + 'if(!e)return "no button";e.click();return "clicked label=" + (window.__mytMenuLast||"");})()'),
    15000, 'js click');
  log('click result=' + r);
  await delay(1500);
  log('hint=' + String(await withTimeout(wc.executeJavaScript(
    '(function(){var e=document.getElementById("mythint");'
    + 'return e ? e.style.display + "|" + e.textContent : "none";})()'), 15000, 'hint')));
  try {
    const png = await withTimeout(wc.capturePage(), 15000, 'capturePage');
    fs.mkdirSync(path.join(os.tmpdir(), 'opencode'), { recursive: true });
    fs.writeFileSync(path.join(os.tmpdir(), 'opencode', 'diag-help.png'), png.toPNG());
    log('screenshot saved');
  } catch (e) { log('screenshot failed ' + e.message); }
  await delay(2500);
  const all = fs.existsSync(gw.logFile) ? fs.readFileSync(gw.logFile, 'utf8') : '';
  const lines = all.split('\n').filter(l => /menu-diag|menu command|wrapper ready|menu\]/.test(l));
  log('--- filtered log ---');
  lines.forEach(l => log(l.slice(0, 500)));
  log('--- last label ---');
  log(String(await withTimeout(wc.executeJavaScript('window.__mytMenuLast || "(none)"'), 15000, 'last')));
  app.quit();
}).catch(e => { log('ERR ' + (e && e.stack ? e.stack : e)); app.exit(1); });
app.on('window-all-closed', () => app.quit());
