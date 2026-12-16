'use strict';

const { app, BrowserWindow, Menu, ipcMain, dialog, shell, safeStorage } = require('electron');
const fs = require('fs');
const path = require('path');
const os = require('os');
const flash = require('./flash');
const accounts = require('./accounts-extended');
const loginService = require('./login-service');
const { GameWindowManager, GAME_URL, findByWcId } = require('./game-window');
const logger = require('./logger');
const resourceManager = require('./resource-manager');
// 2026-12-15 网络波动修复·第 4 点：代理服务整体挪进独立子进程
// （proxy-child.js），主进程只保留 fork/监控/设置推送的 proxy-host 门面。
const swfProxy = require('./proxy-host');
const gameSessionBridge = require('./game-session-bridge');
const { createLocalKnowledgeStore } = require('./local-knowledge');
const { createReplayStore } = require('./pk-replay');
const localLearning = require('./local-learning');
const trayModule = require('./tray');
const settingsStoreModule = require('./settings-store');

// Smoke modes: env var (mac legacy) or CLI flag (`electron . --smoke`), so the
// same commands work in cmd/PowerShell without cross-env.
const SMOKE = process.env.MAIYATANG_SMOKE === '1' || process.argv.indexOf('--smoke') >= 0;
const LOGIN_SMOKE = process.env.MAIYATANG_LOGIN_SMOKE === '1' || process.argv.indexOf('--login-smoke') >= 0;
const DEBUG = process.env.MAIYATANG_DEBUG === '1' || process.argv.indexOf('--debug') >= 0;

// --user and --pass CLI args for debug mode
function cliArg(name, fallback) {
  const idx = process.argv.indexOf(name);
  if (idx >= 0 && idx + 1 < process.argv.length) return process.argv[idx + 1];
  return fallback;
}
const DEBUG_USER = cliArg('--user', null);
const DEBUG_PASS = cliArg('--pass', null);
// 严格本地 SWF 加载的总开关（冒烟测试走原始网络路径，保持 E2E 语义）
const NO_LOCAL_SWF = process.env.MAIYATANG_NO_LOCAL_SWF === '1' || SMOKE || LOGIN_SMOKE;
const PROXY_LOG = logger.tmpFile('sjsj_proxy.log');
const RES_LOG = logger.tmpFile('sjsj_res.log');
const DAILY_AI_LOG = logger.tmpFile('maiyatang_ai_daily.log');

// Windows: stable app id so taskbar pinning / jump lists group our windows.
if (process.platform === 'win32') app.setAppUserModelId('com.maiyatang.sjsj');


// Set on app quit so window-close handlers don't reopen the login window mid-quit.
let quitting = false;
app.on('before-quit', function () {
  quitting = true;
  swfProxy.stop();
  resourceManager.saveSync();
  logger.flushSync(); // persist buffered log lines before exit
});

// --- Flash PPAPI plugin (must be registered before app 'ready') -------------
const flashPath = flash.resolveFlashPath();
if (flashPath) {
  app.commandLine.appendSwitch('ppapi-flash-path', flashPath);
  const flashVersion = flash.resolveFlashVersion(flashPath);
  if (flashVersion) app.commandLine.appendSwitch('ppapi-flash-version', flashVersion);
  console.log('[maiyatang] flash plugin: ' + flashPath + (flashVersion ? ' (v' + flashVersion + ')' : ''));
} else {
  console.log('[maiyatang] flash plugin NOT FOUND; searched:');
  flash.candidates().forEach(function (p) { console.log('  - ' + p); });
}

// Keep game windows rendering while occluded (parity with WKWebView workaround).
app.commandLine.appendSwitch('disable-renderer-backgrounding');
app.commandLine.appendSwitch('disable-backgrounding-occluded-windows');

const manager = new GameWindowManager();
let loginWin = null;
let loginHiddenToTray = false;
let tray = null;
const trayBusyUsers = new Set();
let settingsStore = null;

function resolveDefaultVectorStorePath() {
  const programDir = app.isPackaged ? path.dirname(process.execPath) : app.getAppPath();
  const preferred = path.join(programDir, 'data', 'vector-db');
  try {
    fs.mkdirSync(preferred, { recursive: true });
    fs.accessSync(preferred, fs.constants.W_OK);
    return preferred;
  } catch (_) {
    const fallback = path.join(app.getPath('userData'), 'vector-db');
    try { fs.mkdirSync(fallback, { recursive: true }); } catch (_) { /* report configured path anyway */ }
    return fallback;
  }
}

// 校场 PK 回放目录：优先程序目录 data/pk-replay，不可写时回退用户数据目录。
let pkReplayStore = null;
function resolveReplayRoot() {
  const programDir = app.isPackaged ? path.dirname(process.execPath) : app.getAppPath();
  const preferred = path.join(programDir, 'data', 'pk-replay');
  try {
    fs.mkdirSync(preferred, { recursive: true });
    fs.accessSync(preferred, fs.constants.W_OK);
    return preferred;
  } catch (_) {
    const fallback = path.join(app.getPath('userData'), 'pk-replay');
    try { fs.mkdirSync(fallback, { recursive: true }); } catch (_) { /* 报告配置的路径 */ }
    return fallback;
  }
}

function getReplayStore() {
  if (!pkReplayStore) {
    pkReplayStore = createReplayStore({
      root: resolveReplayRoot(),
      log: function (message) { logDailyAgent('pk.replay', { message: String(message).slice(0, 200) }); }
    });
  }
  return pkReplayStore;
}

// PK 策略文件（BC/PPO 导出）：程序目录 data/pk-policy.json，回退用户数据目录。
let pkPolicyCache = { path: '', mtime: -1, value: null, logged: false };
function resolvePolicyPath() {
  if (process.env.MYT_PK_POLICY) return path.resolve(process.env.MYT_PK_POLICY);
  const programDir = app.isPackaged ? path.dirname(process.execPath) : app.getAppPath();
  const preferred = path.join(programDir, 'data', 'pk-policy.json');
  try { fs.accessSync(preferred, fs.constants.R_OK); return preferred; } catch (_) { /* 回退 */ }
  return path.join(app.getPath('userData'), 'pk-policy.json');
}

function loadPKPolicy() {
  const file = resolvePolicyPath();
  try {
    const stat = fs.statSync(file);
    if (stat.size > 4 * 1024 * 1024) throw new Error('策略文件过大');
    if (pkPolicyCache.path === file && pkPolicyCache.mtime === stat.mtimeMs) return pkPolicyCache.value;
    const value = JSON.parse(fs.readFileSync(file, 'utf8'));
    pkPolicyCache = { path: file, mtime: stat.mtimeMs, value: value, logged: false };
    logDailyAgent('pk.policy.loaded', { file: file, kind: String(value && value.kind || ''),
      featureVersion: Number(value && value.featureVersion) || 0 });
    return value;
  } catch (error) {
    if (!pkPolicyCache.logged) {
      pkPolicyCache.logged = true;
      logDailyAgent('pk.policy.missing', { file: file, error: String(error && error.message || error).slice(0, 120) });
    }
    pkPolicyCache = { path: file, mtime: -1, value: null, logged: true };
    return null;
  }
}

function getSettingsStore() {
  if (!settingsStore) {
    settingsStore = settingsStoreModule.createSettingsStore(app.getPath('userData'), safeStorage, {
      defaultVectorStorePath: resolveDefaultVectorStorePath()
    });
  }
  return settingsStore;
}

function logDailyAgent(event, fields) {
  // Deliberately log metadata only: never write API keys, question text or full model answers.
  let detail = '';
  try { detail = JSON.stringify(fields || {}); } catch (_) { detail = '{}'; }
  logger.append(DAILY_AI_LOG, '[AI-DAY] ' + String(event || 'event') + ' ' + detail.slice(0, 1200));
}

function delay(ms) {
  return new Promise(function (resolve) { setTimeout(resolve, ms); });
}

// --- Login window -----------------------------------------------------------

function showLoginWindow() {
  if (quitting) return null;
  if (loginWin && !loginWin.isDestroyed()) {
    loginHiddenToTray = false;
    loginWin.show();
    loginWin.focus();
    return loginWin;
  }
  loginWin = new BrowserWindow({
    width: 840,
    height: 560,
    resizable: false,
    title: '小熊酱 - 登录',
    backgroundColor: '#0A0E18',
    webPreferences: {
      preload: path.join(__dirname, 'preload-login.js'),
      nodeIntegration: false,
      contextIsolation: true,
      enableRemoteModule: false
    }
  });
  loginWin.setMenu(null); // 移除登录窗口顶部菜单栏（文件/编辑/窗口/帮助）
  // Swift: login window sits on .floating level with the game windows.
  loginWin.setAlwaysOnTop(true, 'floating');
  loginWin.loadFile(path.join(__dirname, '..', 'renderer', 'login', 'index.html'));
  loginWin.on('closed', function () {
    loginWin = null;
    loginHiddenToTray = false;
    // Quit only when no game windows remain (multi-open keeps app alive).
    if (manager.isEmpty && !quitting) app.quit();
  });
  // 关闭/最小化按钮 → 缩到系统托盘（不再退出进程），从托盘图标可继续登录或退出。
  // 托盘不可用（图标缺失）时退回原逻辑：真正关闭窗口。
  loginWin.on('close', function (e) {
    if (quitting || !tray) return;
    e.preventDefault();
    loginHiddenToTray = true;
    loginWin.hide();
  });
  loginWin.on('minimize', function () {
    if (!tray) return;
    loginHiddenToTray = true;
    loginWin.hide();
  });
  return loginWin;
}

// --- 系统托盘 ---------------------------------------------------------------

function minimizeLoginToTray() {
  if (!loginWin || loginWin.isDestroyed() || quitting) return;
  loginHiddenToTray = true;
  loginWin.hide();
}

function openCountFor(username) {
  let n = 0;
  for (let i = 0; i < manager.windows.length; i++) {
    if (manager.windows[i].username === username) n++;
  }
  return n;
}

// 窗口当前是否"看得见"（hide() 掉的、最小化到任务栏的都算隐藏）
function isWindowShown(gw) {
  const w = gw.win;
  return !!w && !w.isDestroyed() && w.isVisible() && !w.isMinimized();
}

function shownCountFor(username) {
  let n = 0;
  for (let i = 0; i < manager.windows.length; i++) {
    if (manager.windows[i].username === username && isWindowShown(manager.windows[i])) n++;
  }
  return n;
}

function accountWindows(username) {
  return manager.windows.filter(function (gw) {
    return gw.username === username && gw.win && !gw.win.isDestroyed();
  });
}

// 托盘里点已有窗口的账号 → 全部隐藏；已全隐藏 → 全部还原显示并置前。
function toggleAccountWindows(username) {
  const wins = accountWindows(username);
  if (!wins.length) return;
  const hide = wins.some(isWindowShown);
  wins.forEach(function (gw) {
    if (hide) {
      gw.win.hide();
    } else {
      if (gw.win.isMinimized()) gw.win.restore();
      gw.win.show();
      gw.win.focus();
    }
  });
  trayBalloon('小熊酱登录器', (hide ? '已隐藏 ' : '已显示 ') + username
    + ' 的窗口（' + wins.length + ' 个）');
  if (tray) tray.rebuild();
}

// 登录窗隐藏时仍要能看到登录反馈 → 通过托盘气泡提示。
function trayBalloon(title, content) {
  if (tray) tray.balloon(title, content);
}

function notifyLoginWindow(payload) {
  if (loginWin && !loginWin.isDestroyed()) {
    loginWin.webContents.send('tray:login-event', payload);
  }
}

// 托盘菜单里点账号 → 直接走 ptlogin → 开游戏窗口。
// 需要验证码时把登录窗拉回来交给人工输入。
async function trayLogin(acc) {
  const username = String(acc && acc.Username || '').trim();
  const password = String(acc && acc.Password || '');
  if (!username || !password) {
    trayBalloon('小熊酱登录器', '账号或密码为空');
    return;
  }
  if (trayBusyUsers.has(username)) return;
  trayBusyUsers.add(username);
  if (tray) tray.rebuild();
  if (tray) tray.balloon('小熊酱登录器', '正在登录 ' + username + ' ...');

  try {
    const result = await loginService.invokePtlogin(username, password);
    if (result.ok) {
      manager.open({ username: username, uid: username, cookies: result.cookies });
      trayBalloon('登录成功', username + ' 已进入游戏');
      notifyLoginWindow({ type: 'success', username: username });
      return;
    }
    if (result.needCaptcha) {
      // 必须人工输验证码 → 拉回登录窗，由登录窗内的验证码弹窗接管。
      showLoginWindow();
      notifyLoginWindow({
        type: 'captcha',
        username: username,
        password: password,
        captchaId: result.captchaId || null,
        image: result.image || null,
        error: result.error || null
      });
      return;
    }
    trayBalloon('登录失败', username + '：' + (result.error || '未知错误'));
    notifyLoginWindow({ type: 'failed', username: username, error: result.error || '未知错误' });
  } catch (e) {
    trayBalloon('登录异常', username + '：' + (e && e.message ? e.message : String(e)));
  } finally {
    trayBusyUsers.delete(username);
    if (tray) tray.rebuild();
  }
}

// 托盘菜单里点账号 → 未开号就登录；已开号就切换窗口隐藏/显示。
function onTrayAccountClick(acc) {
  const username = String(acc && acc.Username || '').trim();
  if (openCountFor(username) > 0) {
    toggleAccountWindows(username);
    return;
  }
  trayLogin(acc);
}

function createTray() {
  tray = trayModule.createTray({
    getAccounts: function () { return accounts.load(); },
    getOpenCount: openCountFor,
    getShownCount: shownCountFor,
    getBusy: function (u) { return trayBusyUsers.has(u); },
    onShowLogin: function () { showLoginWindow(); },
    onAccountClick: onTrayAccountClick,
    onQuit: function () { app.quit(); }
  });
  if (!tray) console.log('[maiyatang] no tray icon — 缩到托盘功能不可用');
}

function sendWindowCount() {
  if (loginWin && !loginWin.isDestroyed()) {
    loginWin.webContents.send('windows:changed', manager.windows.length);
  }
}

// 资源更新进度 → 登录窗（右上角「更新资源文件」的状态行）
function sendResProgress(p) {
  if (loginWin && !loginWin.isDestroyed()) {
    loginWin.webContents.send('res:progress', p);
  }
}
resourceManager.onProgress = sendResProgress;

manager.onChange = function () {
  sendWindowCount();
  if (tray) tray.rebuild();
  // When the last game window closes, bring login back so multi-open can continue
  //（除非用户主动把登录窗缩进了托盘）。
  if (manager.isEmpty && !quitting && !loginHiddenToTray) showLoginWindow();
};

// Probes reported by game-preload.js (per-frame) → per-window log file.
ipcMain.on('game-probe', function (e, data) {
  const gw = findByWcId(e.sender.id);
  if (gw && data) gw.logProbe(data.tag, data.json);
});

// 底部功能菜单条（game-preload.js）→ 直接命令：逻辑在 game-menu.js，
// 主程序和 tools/test-menu-bar.js 共用同一套注册。
require('./game-menu').register(ipcMain, findByWcId, logDailyAgent);

// --- Menu (Windows 版；⌘/Cmd 分支仅为在 mac 上调试保留) ---------------------

function showAbout() {
  dialog.showMessageBox({
    type: 'info',
    title: '关于 ' + app.name,
    message: app.name + ' ' + app.getVersion(),
    detail: [
      '4399《神将世界》登录启动器',
      'Electron ' + process.versions.electron + '（Chromium ' + process.versions.chrome + '）',
      'Node ' + process.versions.node + ' / ' + process.arch + ' / ' + process.platform,
      'Flash: ' + (flashPath || '未找到'),
      '',
      '搜索路径:',
      '  ' + flash.candidates().join('\n  ')
    ].join('\n'),
    buttons: ['确定']
  });
}

function buildMenu() {
  // const isMac = process.platform === 'darwin';
  // const template = [];

  // if (isMac) {
  //   template.push({
  //     label: app.name,
  //     submenu: [
  //       { label: '关于 ' + app.name, role: 'about' },
  //       { type: 'separator' },
  //       { label: '隐藏 ' + app.name, role: 'hide', accelerator: 'Cmd+H' },
  //       { label: '隐藏其他', role: 'hideOthers', accelerator: 'Cmd+Alt+H' },
  //       { type: 'separator' },
  //       { label: '退出', role: 'quit', accelerator: 'Cmd+Q' }
  //     ]
  //   });
  // }
  //
  // template.push({
  //   label: '文件',
  //   submenu: [
  //     {
  //       label: '新开登录（多开）',
  //       accelerator: 'CmdOrCtrl+N',
  //       click: function () { showLoginWindow(); }
  //     },
  //     { type: 'separator' },
  //     { label: '关闭当前窗口', role: 'close', accelerator: 'CmdOrCtrl+W' },
  //     {
  //       label: '缩到托盘',
  //       accelerator: 'CmdOrCtrl+M',
  //       click: function () { minimizeLoginToTray(); }
  //     },
  //     { type: 'separator' },
  //     { label: '退出', role: 'quit', accelerator: isMac ? 'Cmd+Q' : null }
  //   ]
  // });
  //
  // template.push({
  //   label: '编辑',
  //   submenu: [
  //     { label: '撤销', role: 'undo', accelerator: 'CmdOrCtrl+Z' },
  //     { type: 'separator' },
  //     { label: '剪切', role: 'cut', accelerator: 'CmdOrCtrl+X' },
  //     { label: '拷贝', role: 'copy', accelerator: 'CmdOrCtrl+C' },
  //     { label: '粘贴', role: 'paste', accelerator: 'CmdOrCtrl+V' },
  //     { label: '全选', role: 'selectAll', accelerator: 'CmdOrCtrl+A' }
  //   ]
  // });
  //
  // const windowMenu = {
  //   label: '窗口',
  //   submenu: [
  //     { label: '最小化', role: 'minimize' },
  //     { label: '缩放', role: 'zoom' }
  //   ]
  // };
  // if (isMac) {
  //   windowMenu.submenu.push({ type: 'separator' });
  //   windowMenu.submenu.push({ label: '前置全部窗口', role: 'front' });
  // }
  // template.push(windowMenu);
  //
  // template.push({
  //   label: '帮助',
  //   submenu: [
  //     { label: '关于 ' + app.name, click: showAbout },
  //     {
  //       label: '查看日志目录',
  //       click: function () {
  //         shell.openPath(os.tmpdir()); // 探针日志 sjsj_win_*.log 都在这里
  //       }
  //     }
  //   ]
  // });

  // Menu.setApplicationMenu(Menu.buildFromTemplate(template));
}

// --- IPC --------------------------------------------------------------------

ipcMain.handle('accounts:get', function () {
  return accounts.load();
});

ipcMain.handle('accounts:add', function (e, acc) {
  const list = accounts.load();
  const username = String(acc && acc.username || '').trim();
  const password = String(acc && acc.password || '');
  const note = String(acc && acc.note || '').trim();

  let found = -1;
  for (let i = 0; i < list.length; i++) {
    if (list[i].Username === username) { found = i; break; }
  }
  if (found >= 0) {
    list[found].Password = password;
    list[found].Note = note;
  } else {
    list.push({
      Username: username,
      Password: password,
      Note: note
    });
  }
  accounts.save(list);
  if (tray) tray.rebuild();
  return list;
});

ipcMain.handle('accounts:delete', function (e, index) {
  const list = accounts.load();
  if (typeof index === 'number' && index >= 0 && index < list.length) {
    list.splice(index, 1);
    accounts.save(list);
  }
  if (tray) tray.rebuild();
  return list;
});

// 修改指定下标的账号（保持原顺序；账号名可改，改名不产生新条目）
ipcMain.handle('accounts:update', function (e, args) {
  const list = accounts.load();
  const index = args && args.index;
  if (typeof index === 'number' && index >= 0 && index < list.length) {
    list[index] = {
      Username: String(args.username || '').trim(),
      Password: String(args.password || ''),
      Note: String(args.note || '').trim()
    };
    accounts.save(list);
  }
  if (tray) tray.rebuild();
  return list;
});

// 上下移动排序（delta = -1 / +1），落盘后顺序即下次启动顺序
ipcMain.handle('accounts:move', function (e, args) {
  const list = accounts.load();
  const index = args && args.index;
  const delta = args && args.delta;
  if (typeof index === 'number' && typeof delta === 'number' && delta !== 0
    && index >= 0 && index < list.length && index + delta >= 0 && index + delta < list.length) {
    const item = list.splice(index, 1)[0];
    list.splice(index + delta, 0, item);
    accounts.save(list);
  }
  if (tray) tray.rebuild();
  return list;
});

ipcMain.handle('windows:count', function () {
  return manager.windows.length;
});

ipcMain.handle('settings:get', function () {
  return getSettingsStore().getPublic();
});

ipcMain.handle('settings:save', function (e, value) {
  const saved = getSettingsStore().save(value);
  swfProxy.pushSettings(); // 最新设置快照同步给代理子进程（session/agent 路由用）
  return saved;
});

ipcMain.handle('settings:runtime', function () {
  return {
    port: swfProxy.getPort(),
    host: '127.0.0.1',
    localOnly: true,
    gameWindows: manager.windows.length,
    route: '/www_sjsj/myt/launcher/session'
  };
});

// Preload also has an IPC fallback for a game window whose cached proxy port
// went stale while the login controller remained alive.
ipcMain.handle('game-session-status', function (e) {
  if (!findByWcId(e.sender.id)) return { ok: false, service: '' };
  const store = getSettingsStore();
  return gameSessionBridge.sessionPayload(swfProxy.getPort(), store.getPublic());
});

ipcMain.handle('game-agent-request', async function (e, input) {
  const request = input && typeof input === 'object' ? input : {};
  // PK 实时指挥与回放批次每局很多次，不逐条写日志（用量汇总随结算经验保存）。
  const quiet = request.kind === 'pk' && (request.action === 'command' || request.action === 'replay');
  // 在任何门禁之前记录：用于确认请求是否真正到达主进程。
  if (!quiet) logDailyAgent('ipc-request.received', {
    senderId: e.sender.id,
    knownWindow: !!findByWcId(e.sender.id),
    requestId: request.requestId || '',
    action: request.action || 'resolve',
    kind: request.kind || ''
  });
  if (!findByWcId(e.sender.id)) return { ok: false, error: 'game window required' };
  if (request.kind === 'pk' && request.action === 'replay') {
    try {
      const replayStore = getReplayStore();
      const saved = request.meta
        ? await replayStore.finish(request.meta)
        : await replayStore.append(String(request.matchKey || ''), request.rows);
      return Object.assign({ ok: true }, saved);
    } catch (error) {
      return { ok: false, error: String(error && error.message || error).slice(0, 120) };
    }
  }
  const store = getSettingsStore();
  if (!quiet) logDailyAgent('ipc-request', {
    requestId: request.requestId || '',
    action: request.action || 'resolve',
    kind: request.kind || '',
    questionId: Number(request.questionId) || 0,
    hideId: Number(request.hideId) || 0,
    type: Number(request.type) || 0
  });
  return gameSessionBridge.dispatchKnowledge(request, {
    getSettings: function () { return store.getPublic(); },
    getModel: function () { return store.getRuntimeModel(); },
    log: logDailyAgent
  }).then(function (result) {
    // 对位方案请求顺带下发策略权重（约几十 KB），桥在 plan 时加载。
    if (request.kind === 'pk' && request.action === 'plan' && result && result.ok) {
      const policy = loadPKPolicy();
      if (policy) result.policy = policy;
    }
    if (quiet) return result;
    logDailyAgent('ipc-result', {
      requestId: request.requestId || '',
      action: request.action || 'resolve',
      kind: request.kind || '',
      ok: !!(result && result.ok),
      source: result && result.source || '',
      answerIndex: Number(result && result.answerIndex) || 0,
      count: Number(result && result.count) || 0,
      error: result && result.error || ''
    });
    return result;
  });
});

ipcMain.handle('settings:pick-vector-dir', async function () {
  const result = await dialog.showOpenDialog(loginWin && !loginWin.isDestroyed() ? loginWin : undefined, {
    title: '选择答题向量库目录',
    properties: ['openDirectory', 'createDirectory']
  });
  return result.canceled || !result.filePaths || !result.filePaths[0] ? '' : result.filePaths[0];
});

ipcMain.handle('flash:status', function () {
  return { path: flashPath, candidates: flash.candidates() };
});

// 登录窗右上角「缩到托盘」按钮
ipcMain.handle('app:minimize-to-tray', function () {
  minimizeLoginToTray();
  return { tray: !!tray };
});

ipcMain.handle('app:quit', function () {
  app.quit();
});

// --- 本地 SWF 资源 -----------------------------------------------------------

ipcMain.handle('res:status', function () {
  const st = resourceManager.status();
  st.proxyPort = swfProxy.getPort();
  st.proxyEnabled = !!swfProxy.getPort();
  return st;
});

// 手动「更新资源文件」：刷新文件列表 + 逐条校验 + 补全下载
ipcMain.handle('res:update', function () {
  return resourceManager.refresh({ reason: 'manual' });
});

ipcMain.handle('login:do', async function (e, args) {
  const username = String(args && args.username || '').trim();
  const password = String(args && args.password || '');
  if (!username || !password) {
    return { ok: false, error: '账号或密码不能为空', count: manager.windows.length, flash: !!flashPath };
  }
  const result = await loginService.invokePtlogin(username, password, args && args.captcha);
  if (result.ok) {
    manager.open({ username: username, uid: username, cookies: result.cookies });
  }
  return {
    ok: result.ok,
    error: result.error || null,
    count: manager.windows.length,
    flash: !!flashPath,
    needCaptcha: !!result.needCaptcha,
    captchaId: result.captchaId || null,
    image: result.image || null
  };
});

// "换一张" in the captcha dialog: re-fetch the image for the pending challenge.
ipcMain.handle('login:captcha-refresh', async function (e, username) {
  return loginService.refreshCaptcha(username || null);
});

// --- Smoke test (MAIYATANG_SMOKE=1): load game page, screenshot, exit -------

async function runSmoke() {
  console.log('[smoke] flashPath=' + flashPath);
  const gw = manager.open({
    username: 'smoke',
    uid: '0',
    cookies: {},
    startUrl: GAME_URL
  });
  await delay(32000);
  try {
    const img = await gw.win.webContents.capturePage();
    const shot = path.join(os.tmpdir(), 'maiyatang_smoke.png');
    require('fs').writeFileSync(shot, img.toPNG());
    console.log('[smoke] screenshot -> ' + shot);
  } catch (e) {
    console.log('[smoke] capture failed: ' + e.message);
  }
  console.log('[smoke] log: ' + gw.logFile);
  console.log('[smoke] console: ' + gw.consoleLogFile);
  await delay(500);
  app.quit();
}

// --- Login smoke (MAIYATANG_LOGIN_SMOKE=1): real ptlogin E2E -----------------
// Uses the first account from accounts.json: ptlogin HTTP+AES → cookies →
// check URL → game window → screenshot → exit.

async function runLoginSmoke() {
  const list = accounts.load();
  if (!list.length) {
    console.log('[login-smoke] no accounts available');
    app.quit();
    return;
  }
  const acc = list[0];
  console.log('[login-smoke] user=' + acc.Username + ' flash=' + !!flashPath);
  let result;
  try {
    result = await loginService.invokePtlogin(acc.Username, acc.Password);
  } catch (e) {
    console.log('[login-smoke] ptlogin threw: ' + e.message);
    app.quit();
    return;
  }
  console.log('[login-smoke] ptlogin ok=' + result.ok +
    (result.needCaptcha ? ' needCaptcha=true' : '') +
    (result.error ? ' error=' + result.error : ''));
  if (result.needCaptcha) {
    console.log('[login-smoke] captcha required — manual entry needed, quitting');
  }
  if (!result.ok) {
    await delay(500);
    app.quit();
    return;
  }
  const gw = manager.open({ username: acc.Username, uid: acc.Username, cookies: result.cookies });
  await delay(32000);

  // Click the title screen 开始 button (content coords; screenshots are 1x on Windows)
  const btn = { x: 502, y: 467 };
  console.log('[login-smoke] click 开始 @ ' + btn.x + ',' + btn.y);
  try {
    gw.win.webContents.sendInputEvent({ type: 'mouseMove', x: btn.x, y: btn.y });
    await delay(300);
    gw.win.webContents.sendInputEvent({ type: 'mouseDown', x: btn.x, y: btn.y, button: 'left', clickCount: 1 });
    await delay(90);
    gw.win.webContents.sendInputEvent({ type: 'mouseUp', x: btn.x, y: btn.y, button: 'left', clickCount: 1 });
  } catch (e) {
    console.log('[login-smoke] click failed: ' + e.message);
  }

  await delay(15000);
  try {
    const img = await gw.win.webContents.capturePage();
    const shot = path.join(os.tmpdir(), 'maiyatang_login_smoke.png');
    require('fs').writeFileSync(shot, img.toPNG());
    console.log('[login-smoke] screenshot -> ' + shot);
  } catch (e) {
    console.log('[login-smoke] capture failed: ' + e.message);
  }
  console.log('[login-smoke] log: ' + gw.logFile);
  await delay(500);
  app.quit();
}

// --- Debug mode (MAIYATANG_DEBUG=1): auto-login + send F3 -------------------
// Usage: electron . --debug --user 135343597989 --pass 18261487135Wei

async function runDebug() {
  if (!DEBUG_USER || !DEBUG_PASS) {
    console.log('[debug] --user and --pass required');
    app.quit();
    return;
  }
  console.log('[debug] user=' + DEBUG_USER + ' flash=' + !!flashPath);
  let result;
  try {
    result = await loginService.invokePtlogin(DEBUG_USER, DEBUG_PASS);
  } catch (e) {
    console.log('[debug] ptlogin threw: ' + e.message);
    app.quit();
    return;
  }
  console.log('[debug] ptlogin ok=' + result.ok +
    (result.needCaptcha ? ' needCaptcha=true' : '') +
    (result.error ? ' error=' + result.error : ''));
  if (!result.ok) {
    await delay(500);
    app.quit();
    return;
  }
  const gw = manager.open({ username: DEBUG_USER, uid: DEBUG_USER, cookies: result.cookies });
  console.log('[debug] game window opened, waiting 15s for game to load...');
  await delay(15000);
  console.log('[debug] delay complete, sending F3 key...');
  try {
    gw.win.webContents.sendInputEvent({ type: 'keyDown', keyCode: 'F3' });
    console.log('[debug] F3 keyDown sent');
    await delay(50);
    gw.win.webContents.sendInputEvent({ type: 'keyUp', keyCode: 'F3' });
    console.log('[debug] F3 keyUp sent');
  } catch (e) {
    console.log('[debug] F3 key failed: ' + e.message);
  }
  console.log('[debug] app running, check hook-log.txt for output');
  console.log('[debug] hook log: ' + gw.logFile);
}

// --- Lifecycle --------------------------------------------------------------

app.whenReady().then(async function () {
  settingsStore = settingsStoreModule.createSettingsStore(app.getPath('userData'), safeStorage, {
    defaultVectorStorePath: resolveDefaultVectorStorePath()
  });
  swfProxy.setSessionProviders(
    function () { return settingsStore.getPublic(); },
    function () { return settingsStore.getRuntimeModel(); },
    logDailyAgent
  );
  // 回放清理：启动时一次，之后每天一次（按天数与总量）。
  try {
    getReplayStore().prune().catch(function () { /* 清理失败不影响启动 */ });
    setInterval(function () {
      getReplayStore().prune().catch(function () { /* ignore */ });
    }, 24 * 3600 * 1000).unref();
  } catch (_) { /* ignore */ }

  // 随程序发布的武魂/星魂知识库合并进当前向量库（同一版本只导入一次，不动题库/PK 经验）。
  setTimeout(function () {
    try {
      const dir = String(settingsStore.getPublic().vectorStorePath || '').trim();
      if (!dir) return;
      const store = createLocalKnowledgeStore(dir);
      // 使用新的 importGameDataAll 方法导入到所有知识库
      const results = store.importGameDataAll(gameSessionBridge.GAME_DATA_FILE);
      for (const [feature, result] of Object.entries(results)) {
        if (result.imported || result.error) logDailyAgent('knowledge.game-data', { feature: feature, ...result });
      }
    } catch (e) {
      logDailyAgent('knowledge.game-data', { imported: false, error: String(e && e.message || e) });
    }
  }, 1500);

  // 本地 SWF 仓库 + 严格本地代理：必须在任何游戏窗口 setProxy 之前就绪。
  try {
    await resourceManager.init({
      userData: app.getPath('userData'),
      log: function (m) { logger.append(RES_LOG, m); }
    });
  } catch (e) {
    console.log('[maiyatang] resource manager init failed: ' + e.message);
  }

  if (!NO_LOCAL_SWF) {
    try {
      await swfProxy.start({
        log: function (m) { logger.append(PROXY_LOG, m); }
      });
    } catch (e) {
      console.log('[maiyatang] swf proxy failed to start: ' + e.message);
      swfProxy.stop();
    }
  }

  buildMenu();
  if (!SMOKE && !LOGIN_SMOKE && !DEBUG) createTray();
  showLoginWindow();
  if (!SMOKE && !LOGIN_SMOKE && process.env.MAIYATANG_LEARNING !== '0') {
    localLearning.ensureStarted({
      log: function (m) { console.log(m); },
      logFile: logger.tmpFile('maiyatang_local_learning.log')
    }).catch(function (e) { console.log('[后台学习] ' + e.message); });
  }

  // 每周四第一次启动 → 刷新一次文件列表（后台跑，进度推给登录窗）
  if (swfProxy.getPort()) {
    resourceManager.maybeWeeklyRefresh().catch(function (e) {
      console.log('[maiyatang] thursday refresh failed: ' + e.message);
    });
  }

  if (SMOKE) {
    // Smoke mode: hide the login window, drive the game window directly.
    if (loginWin && !loginWin.isDestroyed()) loginWin.hide();
    runSmoke();
  } else if (LOGIN_SMOKE) {
    if (loginWin && !loginWin.isDestroyed()) loginWin.hide();
    runLoginSmoke();
  } else if (DEBUG) {
    if (loginWin && !loginWin.isDestroyed()) loginWin.hide();
    await runDebug();
  }
});

app.on('activate', function () {
  if (!loginWin && manager.isEmpty) showLoginWindow();
});

app.on('window-all-closed', function () {
  // 与 macOS 版一致：退出只由 loginWin 'closed' + manager.onChange 的显式逻辑
  // 决定（最后一个游戏窗关闭 → 重新弹出登录窗；登录窗关闭且无游戏窗 → quit）。
  // 若在这里直接 app.quit()，会和「重新弹出登录窗」竞争，打断多开流程。
});
