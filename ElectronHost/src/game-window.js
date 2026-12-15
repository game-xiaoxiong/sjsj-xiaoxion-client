'use strict';

const { BrowserWindow, screen } = require('electron');
const logger = require('./logger');
const accounts = require('./accounts');
const swfProxy = require('./proxy-host'); // 代理在独立子进程，这里只读端口

// Same check URL as GameWindowController.swift — 4399 validates the ptlogin
// cookie and redirects into game.html.
const CHECK_URL =
  'http://ptlogin.4399.com/ptlogin/checkKidLoginUserCookie.do'
  + '?appId=kid_sjsj'
  + '&gameUrl=http%3A%2F%2Fsjsj-client.wanwan4399.com%2Fwww_sjsj%2Fgame.html'
  + '&css=&level=8&loginLevel=8&regLevel=8'
  + '&onLineStart=false&show=1&isCrossDomain=1&canBack=true'
  + '&retUrl=http%3A%2F%2Fsjsj-client.wanwan4399.com%2Fwww_sjsj%2Fgame.html';

const GAME_URL = 'http://sjsj-client.wanwan4399.com/www_sjsj/game.html';

const CONTENT_W = 1000;
const CONTENT_H = 560;   // Flash 舞台高度（SWF 固定 1000x560）
const MENU_H = 144;      // 窗口底部功能菜单条（HTML，不属于 Flash；含一级/二级 sheet 页签 + 天命兽配置行，96 的 1.5 倍）

function delay(ms) {
  return new Promise(function (resolve) { setTimeout(resolve, ms); });
}

// Deterministic per-account store id — byte-for-byte port of the double FNV-style
// hash in GameWindowController.swift so persistent stores stay isolated per account.
function accountStoreId(username) {
  const M = 0xffffffffffffffffn;
  const F = 0x100000001b3n;
  let h1 = 0xcbf29ce484222325n;
  let h2 = 0x84222325cbf29ce4n;
  const bytes = Buffer.from(username, 'utf8');
  for (let i = 0; i < bytes.length; i++) {
    const b = BigInt(bytes[i]);
    h1 = ((h1 ^ b) * F) & M;
    h2 = ((h2 * F) ^ b) & M;
  }
  const out = [];
  for (let i = 0; i < 8; i++) out.push(Number((h1 >> (8n * BigInt(i))) & 0xffn));
  for (let i = 0; i < 8; i++) out.push(Number((h2 >> (8n * BigInt(i))) & 0xffn));
  const hex = out.map(function (b) { return b.toString(16).padStart(2, '0'); }).join('');
  return hex.slice(0, 8) + '-' + hex.slice(8, 12) + '-' + hex.slice(12, 16) + '-'
    + hex.slice(16, 20) + '-' + hex.slice(20);
}

function extractParam(url, name) {
  const key = name + '=';
  const idx = url.indexOf(key);
  if (idx < 0) return null;
  let rest = url.slice(idx + key.length);
  const amp = rest.indexOf('&');
  if (amp >= 0) rest = rest.slice(0, amp);
  try { return decodeURIComponent(rest); } catch (e) { return rest; }
}

function hostOf(url) {
  try { return new URL(url).hostname; } catch (e) { return ''; }
}

// Window title = 小熊酱 [保存的备注]; 账号未保存过（或备注为空）→ 暂未保存.
function titleNote(username) {
  try {
    const list = accounts.load();
    for (let i = 0; i < list.length; i++) {
      if (list[i] && list[i].Username === username) {
        return String(list[i].Note || '').trim() || '暂未保存';
      }
    }
  } catch (e) {
    // fall through → 暂未保存
  }
  return '暂未保存';
}

function windowTitle(username) {
  return '小熊酱 [' + titleNote(username) + ']';
}

// Probe/console log file prefix: Windows sjsj_win_*, macOS sjsj_mac_*.
const LOG_PREFIX = process.platform === 'win32' ? 'sjsj_win' : 'sjsj_mac';

// webContents id -> GameWindow (routes probe IPC from game-preload.js)
const byWcId = new Map();

class GameWindow {
  constructor(opts) {
    this.username = opts.username;
    this.uid = opts.uid;
    this.cookies = opts.cookies || {};
    this.instanceId = opts.instanceId;
    this.startUrl = opts.startUrl || CHECK_URL;
    this.onClose = opts.onClose || function () {};

    this.logFile = logger.tmpFile(LOG_PREFIX + '_' + this.uid + '_' + this.instanceId + '.log');
    this.consoleLogFile = logger.tmpFile(LOG_PREFIX + '_console_' + this.uid + '_' + this.instanceId + '.log');

    this.gameLoaded = false;
    this.didInitialFocus = false;
    this.timers = [];
    this.livenessTimer = null;
    this.closed = false;
    this.win = null;

    // console-message rate limit (per second, per window)
    this.consoleQuota = 0;
    this.consoleQuotaAt = 0;
    this.consoleDropped = 0;
  }

  log(msg) { logger.append(this.logFile, msg); }

  logConsole(msg) {
    const now = Date.now();
    if (now - this.consoleQuotaAt >= 1000) {
      if (this.consoleDropped > 0) {
        logger.append(this.consoleLogFile, '[' + this.consoleDropped + ' lines dropped (rate limit)]');
        this.consoleDropped = 0;
      }
      this.consoleQuotaAt = now;
      this.consoleQuota = 60;
    }
    if (this.consoleQuota <= 0) {
      this.consoleDropped++;
      return;
    }
    this.consoleQuota--;
    logger.append(this.consoleLogFile, msg);
  }

  later(ms, fn) {
    const self = this;
    const t = setTimeout(function () {
      if (!self.closed) fn();
    }, ms);
    this.timers.push(t);
    return t;
  }

  open() {
    const partition = 'persist:acc_' + accountStoreId(this.username);
    // 内容区必须正好 1000x560 + 底部菜单条，否则 Flash 舞台底部会被裁掉（对等 Swift contentRect）。
    const win = new BrowserWindow({
      width: CONTENT_W,
      height: CONTENT_H + MENU_H + 20,  // Electron 11 Windows: resizable:false 时外框少算约 20px，补偿避免底部被裁
      useContentSize: true,           // width/height 按内容区解释（外框另加标题栏/边框）
      title: windowTitle(this.username),
      backgroundColor: '#000000',
      resizable: false,               // 锁定窗口大小，不允许调整
      webPreferences: {
        partition: partition,
        plugins: true,               // Pepper Flash (PPAPI) must be enabled
        backgroundThrottling: false, // keep RAF/timers alive while occluded (挂机)
        nodeIntegration: false,
        nodeIntegrationInSubFrames: true, // inject preload into the game.html iframe
        contextIsolation: false,     // page-world probes (SWF expandos), like Swift injection
        preload: require('path').join(__dirname, 'game-preload.js'),
        enableRemoteModule: false,
        autoplayPolicy: 'no-user-gesture-required',
        webviewTag: false
      }
    });
    this.win = win;

    win.setContentSize(CONTENT_W, CONTENT_H + MENU_H + 20); // 补偿外框计算误差，确保内容区完整
    win.setMenu(null); // 移除游戏窗口顶部菜单栏（文件/编辑/窗口/帮助）

    const wa = screen.getPrimaryDisplay().workArea;
    const bounds = win.getBounds(); // window frame (includes title bar)
    const step = ((this.instanceId - 1) % 6) * 28;
    let x = wa.x + wa.width - bounds.width - 16 + step;
    let y = wa.y + wa.height - bounds.height - 16 - step; // AppKit y-up cascade → screen y-down
    x = Math.min(x, wa.x + wa.width - bounds.width - 8);
    y = Math.max(y, wa.y + 8);
    win.setPosition(Math.round(x), Math.round(y));
    const wc = win.webContents;
    this.wcId = wc.id;
    byWcId.set(wc.id, this);

    // logout_tip.js 的 onbeforeunload 在游戏内返回提示语，会阻止窗口关闭，
    // 且 Electron 不弹原生确认框 → 点关闭无反应。Swift 宿主（NSWindow 直接
    // 关闭，从不展示该确认）对等处理：忽略阻止。
    wc.on('will-prevent-unload', function (event) {
      event.preventDefault();
      this.log('beforeunload prevented close; ignored');
    }.bind(this));

    wc.on('did-start-navigation', function (e, url, isInPlace, isMainFrame) {
      if (isMainFrame) this.log('nav start: ' + url);
    }.bind(this));

    wc.on('did-finish-load', function () {
      this.handleDidFinish();
    }.bind(this));

    wc.on('did-fail-load', function (e, code, desc, url, isMainFrame) {
      if (isMainFrame) this.log('nav fail: ' + code + ' ' + desc + ' ' + (url || ''));
    }.bind(this));

    wc.on('console-message', function (event, level, message, line, sourceId) {
      const levels = ['verbose', 'info', 'warning', 'error', 'debug'];
      const lv = levels[level] || String(level);
      this.logConsole('[' + lv + '] ' + message + (line ? ' (' + sourceId + ':' + line + ')' : ''));
    }.bind(this));

    wc.on('new-window', function (e) {
      // Swift's WKUIDelegate doesn't create auxiliary views either.
      this.log('blocked new-window: ' + (e.url || ''));
      e.preventDefault();
    }.bind(this));

    win.on('closed', function () {
      this.handleClosed();
    }.bind(this));

    this.log('game window init user=' + this.username + ' uid=' + this.uid
      + ' instance=' + this.instanceId + ' partition=' + partition);

    this.startCookieFlow();
    return win;
  }

  handleClosed() {
    if (this.closed) return;
    this.closed = true;
    if (this.wcId !== undefined) byWcId.delete(this.wcId);
    for (let i = 0; i < this.timers.length; i++) clearTimeout(this.timers[i]);
    this.timers = [];
    if (this.livenessTimer) { clearInterval(this.livenessTimer); this.livenessTimer = null; }
    this.log('window will close instance=' + this.instanceId);
    this.onClose(this);
  }

  // MARK: - Cookie + navigation flow (port of startCookieFlow)

  async setCookie(props) {
    try {
      await this.win.webContents.session.cookies.set(props);
      this.log('cookie: ' + props.name + '=' + String(props.value).slice(0, 24) + ' @ ' + (props.domain || props.url));
    } catch (e) {
      this.log('cookie err: ' + props.name + ' @ ' + (props.domain || props.url) + ': ' + (e && e.message ? e.message : e));
    }
  }

  async dumpCookies(tag) {
    try {
      const all = await this.win.webContents.session.cookies.get({});
      const names = (all || []).map(function (c) { return c.name + '@' + c.domain + c.path; }).sort().join(', ');
      this.log('cookies[' + tag + '] (' + (all ? all.length : 0) + '): ' + names);
    } catch (e) {
      this.log('cookies[' + tag + '] err: ' + (e && e.message ? e.message : e));
    }
  }

  async startCookieFlow() {
    const self = this;
    this.log('injecting cookies for ' + this.username + ' (uid=' + this.uid + ')');

    // 本会话流量走本地资源代理（SWF 严格本地，其余透传）。
    // 必须在第一次导航前 await 完成；失败就退回直连（不会比原来更差）。
    const proxyPort = swfProxy.getPort();
    if (proxyPort) {
      try {
        await this.win.webContents.session.setProxy({
          proxyRules: 'http=127.0.0.1:' + proxyPort,
          // 2026-11-29 卡顿优化：统计/风控上报域名直连，不再占用本地代理的
          // 全局并发闸门（这些域名频繁 socket hang up，重试会长时间占槽）。
          // 注意：sjsj-client.wanwan4399.com 必须继续走代理（hook 注入点）。
          proxyBypassRules: '4399.com,*.4399.com,link.wanwan4399.com,pv.sohu.com,log.catearsgame.com'
        });
        this.log('session proxy -> 127.0.0.1:' + proxyPort);
      } catch (e) {
        this.log('setProxy failed: ' + (e && e.message ? e.message : e));
      }
    }

    const gameDomains = [
      'http://sjsj-client.wanwan4399.com/',
      'http://ptlogin.4399.com/',
      'http://4399.com/',
      'http://sjsj.4399.com/'
    ];

    // Pre-set shenjiangshijie_uid first (mirrors Windows flow).
    // All cookie writes go through the same cookie store — run them in
    // parallel (Swift does the same via DispatchGroup), awaiting every result
    // so navigation still starts only after the store has them.
    const uidWrites = [];
    for (let i = 0; i < gameDomains.length; i++) {
      const d = gameDomains[i];
      uidWrites.push(this.setCookie({
        url: d,
        domain: hostOf(d),
        path: '/',
        name: 'shenjiangshijie_uid',
        value: String(this.uid)
      }));
    }

    // Auth cookies: domain ".4399.com" mirrors Windows InternetSetCookie("http://.4399.com/")
    const authDomains = [
      { domain: '.4399.com', url: 'http://4399.com/' },
      { domain: 'sjsj-client.wanwan4399.com', url: 'http://sjsj-client.wanwan4399.com/' }
    ];
    const names = Object.keys(this.cookies);
    const authWrites = [];
    for (let i = 0; i < names.length; i++) {
      for (let j = 0; j < authDomains.length; j++) {
        authWrites.push(this.setCookie({
          url: authDomains[j].url,
          domain: authDomains[j].domain,
          path: '/',
          name: names[i],
          value: String(this.cookies[names[i]])
        }));
      }
    }

    await Promise.all(uidWrites);
    await Promise.all(authWrites);

    this.dumpCookies('post-injection');
    await delay(300);
    this.log('navigating to check URL');
    this.win.loadURL(this.startUrl);
  }

  // MARK: - Navigation handling (port of didFinish)

  handleDidFinish() {
    const wc = this.win.webContents;
    const url = wc.getURL() || '';
    this.log('doc: ' + url + ' isVisible=' + this.win.isVisible());

    if (!this.didInitialFocus) {
      this.didInitialFocus = true;
      this.win.show();
      this.win.focus();
    }

    if (url.indexOf('game.html') >= 0 && !this.gameLoaded) {
      this.gameLoaded = true;
      this.log('game.html detected');
      this.dumpCookies('game.html');

      const realUid = extractParam(url, 'uid');
      if (realUid) {
        this.log('set shenjiangshijie_uid=' + realUid + ' from game URL');
        this.setCookie({
          url: 'http://sjsj-client.wanwan4399.com/',
          domain: 'sjsj-client.wanwan4399.com',
          path: '/',
          name: 'shenjiangshijie_uid',
          value: realUid
        });
      }
      const realUser = extractParam(url, 'username');
      if (realUser) {
        this.log('game username=' + realUser);
        this.win.setTitle(windowTitle(this.username));
      }

      // Wrap game.html in a fullscreen iframe so the SWF's `self!=top` check is true
      // (same as Windows/macOS WebKit builds)。窗口底部再留一条 HTML 功能菜单条
      // （#menubar，由 game-preload.js 填 sheet 页签与按钮），游戏区高度 = 100% - MENU_H。
      const safeUrl = url.replace(/&/g, '&amp;');
      const html = '<!DOCTYPE html><html><head><meta charset="utf-8"><style>'
        + '*{margin:0!important;padding:0!important;border:0!important;box-sizing:border-box!important}'
        + 'html,body{width:100%!important;height:100%!important;overflow:hidden!important;background:#000!important}'
        + '#gf{position:fixed!important;top:0!important;left:0!important;width:100%!important;height:calc(100% - ' + MENU_H + 'px)!important;border:0!important;margin:0!important;padding:0!important;background:#000!important}'
        + '#menubar{position:fixed!important;left:0!important;bottom:0!important;width:100%!important;height:' + MENU_H + 'px!important;display:flex!important;flex-direction:column!important;background:#ffffff!important;border-top:1px solid #999999!important;overflow:hidden!important;font-family:"Microsoft YaHei",sans-serif!important}'
        + '#mtabs{display:flex!important;flex:0 0 28px!important;height:28px!important;background:#f5f5f5!important;border-bottom:1px solid #cccccc!important}'
        + '.mtab{flex:0 0 auto!important;min-width:78px!important;height:28px!important;padding:0 14px!important;font:13px/26px "Microsoft YaHei",sans-serif!important;color:#333333!important;background:transparent!important;border:0!important;border-right:1px solid #dddddd!important;cursor:pointer!important;user-select:none!important}'
        + '.mtab.on{color:#000000!important;background:#ffffff!important;border-bottom:2px solid #333333!important;font-weight:bold!important}'
        + '#mpanes{display:flex!important;flex:1!important;position:relative!important}'
        + '.mpane{display:none!important;flex:1!important;align-items:center!important;align-content:flex-start!important;flex-wrap:wrap!important;gap:6px!important;padding:6px 8px!important}'
        + '.mpane.on{display:flex!important}'
        + '#mpanes .mpane[data-pane="pk"].on,#mpanes .mpane[data-pane="other"].on{flex-direction:column!important;align-items:stretch!important;align-content:flex-start!important;flex-wrap:nowrap!important;gap:0!important}'
         + '#msubs,.msubs{display:flex!important;flex:0 0 100%!important;flex-basis:100%!important;width:100%!important;min-width:100%!important;height:26px!important;background:#f5f5f5!important;border-bottom:1px solid #cccccc!important;gap:0!important}'
        + '.msub{flex:0 0 auto!important;height:26px!important;padding:0 12px!important;font:12px/26px "Microsoft YaHei",sans-serif!important;color:#333333!important;background:transparent!important;border:0!important;border-right:1px solid #dddddd!important;cursor:pointer!important;user-select:none!important}'
        + '.msub.on{color:#000000!important;background:#ffffff!important;border-bottom:2px solid #333333!important;font-weight:bold!important}'
        // #mpane 是横向 flex 且 wrap：#msubs 与 #msubpanes 各占一整行，
        // 所以这里必须是 flex-basis:100%（宽度），高度用 height 固定。
        + '#msubpanes,.msubpanes{display:flex!important;flex:0 0 100%!important;width:100%!important;height:72px!important;min-height:0!important;overflow:hidden!important}'
        + '.msubpane{display:none!important;flex:1 1 auto!important;height:72px!important;min-height:0!important;align-items:center!important;align-content:center!important;flex-wrap:wrap!important;gap:4px 6px!important;overflow:hidden!important}'
        + '.msubpane.on{display:flex!important}'
        + '.mbtn{flex:0 0 auto!important;height:26px!important;padding:0 9px!important;font:12px/26px "Microsoft YaHei",sans-serif!important;color:#000000!important;background:#ffffff!important;border:1px solid #cccccc!important;border-radius:4px!important;cursor:pointer!important;user-select:none!important;white-space:nowrap!important}'
        + '.mbtn.on{color:#000000!important;background:#e0eedd!important;border-color:#66a366!important}'
        + '.mbtn:hover{background:#f0f0f0!important;color:#000000!important}'
        + '.mbtn.on:hover{background:#d0e6cc!important}'
        + '.mbtn:active{background:#dddddd!important;color:#000000!important}'
        + '.tmrow{display:flex!important;flex:0 0 100%!important;align-items:center!important;gap:6px!important}'
        + '#pkcount{width:60px!important;text-align:center!important}'
        + '#pklog{min-width:100px!important}'
        + '.tmchk{flex:0 0 auto!important;display:inline-flex!important;align-items:center!important;gap:3px!important;font:12px/22px "Microsoft YaHei",sans-serif!important;color:#000000!important;white-space:nowrap!important;cursor:pointer!important;user-select:none!important}'
        + '.tmchk input{margin:0!important;width:13px!important;height:13px!important}'
        + '.tmdisabled{color:#999999!important;cursor:default!important}'
        + '.tmctl{flex:0 0 auto!important;height:24px!important;padding:0 4px!important;font:12px/22px "Microsoft YaHei",sans-serif!important;color:#000000!important;background:#ffffff!important;border:1px solid #cccccc!important;border-radius:3px!important}'
        + '#tmdung{width:130px!important}'
        + '#tmcount{width:60px!important}'
        + '.tmhint{flex:0 0 auto!important;font:11px/22px "Microsoft YaHei",sans-serif!important;color:#666666!important;white-space:nowrap!important}'
        + '.stonerow{gap:10px!important;padding-top:2px!important}'
        + '.stone{flex:0 0 auto!important;font:12px/20px "Microsoft YaHei",sans-serif!important;font-weight:bold!important;white-space:nowrap!important}'
        + '.basicwrap{display:flex!important;flex:0 0 100%!important;align-items:stretch!important;gap:8px!important;min-height:64px!important}'
        + '.basicleft{flex:1!important;display:flex!important;flex-direction:column!important;justify-content:center!important;gap:3px!important;padding:6px 10px!important;background:#e0eedd!important;border:1px solid #66a366!important;border-radius:4px!important;overflow-y:auto!important;overflow-x:hidden!important}'
        + '.basicright{flex:0 0 auto!important;display:flex!important;flex-direction:column!important;justify-content:center!important;gap:6px!important;padding:6px 12px!important;background:#ffe8e8!important;border:1px solid #cc6666!important;border-radius:4px!important}'
        + '.other-status{flex:0 0 100%!important;max-height:26px!important;overflow:hidden!important;white-space:nowrap!important;text-overflow:ellipsis!important;padding:3px 8px!important;font:11px/18px "Microsoft YaHei",sans-serif!important;color:#275b3a!important;background:#f1f8f3!important;border:1px solid #c8ddce!important;border-radius:4px!important}'
        + '.soultitle{font:bold 13px/20px "Microsoft YaHei",sans-serif!important;color:#1a4d1a!important;white-space:nowrap!important;overflow:hidden!important;text-overflow:ellipsis!important}'
        + '#controllerstatus{font-size:11px!important;color:#246b45!important}'
        + '#controllerstatus.controller-offline{color:#a85b4b!important}'
        + '.soulinfo{font:12px/18px "Microsoft YaHei",sans-serif!important;color:#333333!important;white-space:normal!important;word-break:break-all!important;overflow:hidden!important}'
        + '#catchsoul{width:150px!important}'
        + '.tmlog{flex:1!important;min-width:120px!important;height:24px!important;line-height:22px!important;overflow:hidden!important;white-space:nowrap!important;text-overflow:ellipsis!important;padding:0 6px!important;font:12px/22px "Microsoft YaHei",sans-serif!important;color:#000000!important;background:#fafafa!important;border:1px solid #dddddd!important;border-radius:3px!important}'
        + '.tmbtn{flex:0 0 auto!important;height:26px!important;min-width:58px!important;padding:0 12px!important;font:12px/26px "Microsoft YaHei",sans-serif!important;color:#000000!important;background:#ffffff!important;border:1px solid #999999!important;border-radius:4px!important;cursor:pointer!important;user-select:none!important}'
        + '.tmbtn.on{background:#e0eedd!important;border-color:#66a366!important}'
        + '.tmbtn:hover{background:#f0f0f0!important}'
        // 日常面板：左右两栏平铺（副本分组 / 功能）+ 「更多」浮层 + 底部日志与执行按钮
        + '.dailywrap{flex:0 0 100%!important;display:flex!important;flex-direction:column!important;gap:2px!important;height:72px!important;max-height:72px!important;min-height:0!important;overflow:hidden!important}'
        + '.dailypanes{flex:1 1 auto!important;display:flex!important;gap:6px!important;min-height:0!important;overflow:hidden!important}'
        + '.dailycol{position:relative!important;flex:1 1 0!important;display:flex!important;align-items:flex-start!important;gap:4px!important;min-width:0!important;min-height:0!important;padding:3px 4px!important;background:#ffffff!important;border:1px solid #cccccc!important;border-radius:3px!important;overflow:hidden!important}'
        + '.dailyflat{flex:1 1 auto!important;display:flex!important;flex-wrap:wrap!important;align-content:flex-start!important;gap:2px 6px!important;min-width:0!important;overflow:hidden!important}'
        + '.dailycol .tmchk{font-size:11px!important;line-height:16px!important;flex:0 0 auto!important}'
        + '.dropbtn{flex:0 0 auto!important;height:18px!important;padding:0 5px!important;font:11px/16px "Microsoft YaHei",sans-serif!important;color:#333333!important;background:#f5f5f5!important;border:1px solid #cccccc!important;border-radius:3px!important;cursor:pointer!important;user-select:none!important}'
        + '.dropbtn:hover{background:#e8e8e8!important}'
        + '.dailybar{flex:0 0 26px!important;display:flex!important;align-items:center!important;gap:6px!important;background:#ffffff!important;border-top:1px solid #dddddd!important}'
        + '.dailybar .tmlog{flex:1!important;min-width:0!important}'
        // 「更多」浮层：fixed 弹在菜单条上方，不占面板高度
        + '.mytdrop{display:none!important;position:fixed!important;z-index:9999!important;max-height:170px!important;overflow-y:auto!important;overflow-x:hidden!important;padding:4px 8px!important;background:#ffffff!important;border:1px solid #999999!important;border-radius:4px!important;box-shadow:0 2px 8px rgba(0,0,0,.35)!important;font:11px/16px "Microsoft YaHei",sans-serif!important}'
        + '.mytdrop.on{display:block!important}'
        + '.mytdrop .dgrp{font:bold 11px/16px "Microsoft YaHei",sans-serif!important;color:#1a4d1a!important;margin-top:3px!important}'
        + '.mytdrop .dgrp:first-child{margin-top:0!important}'
        + '.mydtiles{display:flex!important;flex-wrap:wrap!important;gap:2px 10px!important}'
        + '.mytdrop .tmchk{font-size:11px!important;line-height:16px!important}'
        + '.mytdrop .dungselectall{display:flex!important;padding-bottom:4px!important;margin-bottom:3px!important;border-bottom:1px solid #dddddd!important;font-weight:bold!important}'
        + '#mythint{display:none;position:fixed!important;right:8px!important;bottom:100px!important;padding:6px 12px!important;background:#ffffff!important;border:1px solid #999999!important;color:#000000!important;font:12px/18px "Microsoft YaHei",sans-serif!important;z-index:9999!important}'
        + '</style></head><body>'
        + '<iframe id="gf" src="' + safeUrl + '" scrolling="no" allowfullscreen="true"'
        + ' style="position:fixed!important;top:0!important;left:0!important;width:100%!important;height:calc(100% - ' + MENU_H + 'px)!important;border:0!important;margin:0!important;padding:0!important;background:#000!important"></iframe>'
        + '<div id="menubar"></div>'
        + '</body></html>';
      this.log('loading iframe wrapper for ' + safeUrl.slice(0, 180));
      wc.loadURL('data:text/html;charset=utf-8,' + encodeURIComponent(html));
      return;
    }

    if (url.indexOf('about:') === 0 || url.indexOf('data:') === 0) {
      // Wrapper shell loaded — probes are scheduled by game-preload.js in each frame.
      this.log('wrapper ready');
    }
  }

  // MARK: - Probes arrive from game-preload.js via IPC (routed by webContents id)

  logProbe(tag, json) {
    this.log('probe[' + tag + ']: ' + json);
  }
}

class GameWindowManager {
  constructor() {
    this.windows = [];
    this.nextId = 1;
    this.onChange = null;
  }

  get isEmpty() { return this.windows.length === 0; }

  open(opts) {
    const instanceId = this.nextId++;
    const self = this;
    const gw = new GameWindow(Object.assign({}, opts, {
      instanceId: instanceId,
      onClose: function (w) { self.remove(w); }
    }));
    this.windows.push(gw);
    gw.open();
    this.notify();
    return gw;
  }

  remove(gw) {
    const idx = this.windows.indexOf(gw);
    if (idx >= 0) this.windows.splice(idx, 1);
    this.notify();
  }

  notify() {
    if (typeof this.onChange === 'function') this.onChange(this);
  }
}

module.exports = { GameWindow, GameWindowManager, findByWcId, CHECK_URL, GAME_URL, accountStoreId, windowTitle };

function findByWcId(id) {
  return byWcId.get(id) || null;
}
