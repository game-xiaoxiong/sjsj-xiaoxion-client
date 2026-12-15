// api-bridge.js —— 把 Electron 版 `window.api`（preload-login.js）桥接到 Tauri 命令。
// 在登录窗/游戏窗的初始化脚本里注入，先于页面脚本执行（等价 preload）。
// 页面代码（login.js / login-settings.js）无需改动即可在 Tauri 下运行。

(function () {
  'use strict';

  // Tauri 2 全局注入（withGlobalTauri: true）
  var invoke = function (cmd, args) {
    return window.__TAURI__.core.invoke(cmd, args || {});
  };
  var listen = function (event, cb) {
    return window.__TAURI__.event.listen(event, function (e) { cb(e.payload); });
  };
  var currentWin = function () {
    return window.__TAURI__.window.getCurrentWindow();
  };

  // 记住最近一次验证码挑战 id：refreshCaptcha(username) 在 UI 里只传 username，
  // 但 Rust 命令需要 captcha_id，由这里在 login 返回时自动记录。
  var lastCaptchaId = null;

  window.api = {
    getAccounts: function () { return invoke('accounts_get'); },
    addAccount: function (acc) { return invoke('accounts_add', { acc: acc }); },
    updateAccount: function (index, acc) {
      return invoke('accounts_update', { args: Object.assign({ index: index }, acc) });
    },
    moveAccount: function (index, delta) {
      return invoke('accounts_move', { args: { index: index, delta: delta } });
    },
    deleteAccount: function (index) { return invoke('accounts_delete', { index: index }); },

    login: function (username, password, captcha) {
      return invoke('login_do', { args: { username: username, password: password, captcha: captcha || null } })
        .then(function (r) {
          if (r && r.needCaptcha && r.captchaId) lastCaptchaId = r.captchaId;
          return r;
        });
    },
    refreshCaptcha: function () {
      // UI 只传 username，这里补上记录的 captchaId
      return invoke('login_captcha_refresh', { username: '', captchaId: lastCaptchaId || '' });
    },

    windowCount: function () { return invoke('windows_count'); },

    getSettings: function () { return invoke('settings_get'); },
    saveSettings: function (value) { return invoke('settings_save', { value: value }); },
    settingsRuntime: function () { return invoke('settings_runtime'); },
    pickVectorDir: function () {
      // 系统目录选择对话框（tauri-plugin-dialog）
      return window.__TAURI__.dialog.open({ directory: true })
        .then(function (p) { return p || ''; });
    },

    flashStatus: function () { return invoke('flash_status'); },
    resStatus: function () { return invoke('res_status'); },
    resUpdate: function () { return Promise.resolve({ ok: true, items: [] }); },
    onResProgress: function (cb) { return listen('res:progress', cb); },
    onWindowsChanged: function (cb) { return listen('windows:changed', cb); },

    minimizeToTray: function () { return currentWin().hide(); },
    quitApp: function () { return invoke('app_quit'); },
    onTrayLoginEvent: function (cb) { return listen('tray:login-event', cb); }
  };
})();
