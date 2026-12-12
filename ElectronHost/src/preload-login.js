'use strict';

const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('api', {
  getAccounts: function () { return ipcRenderer.invoke('accounts:get'); },
  addAccount: function (acc) { return ipcRenderer.invoke('accounts:add', acc); },
  updateAccount: function (index, acc) {
    return ipcRenderer.invoke('accounts:update', Object.assign({ index: index }, acc));
  },
  moveAccount: function (index, delta) {
    return ipcRenderer.invoke('accounts:move', { index: index, delta: delta });
  },
  deleteAccount: function (index) { return ipcRenderer.invoke('accounts:delete', index); },
  login: function (username, password, captcha) {
    return ipcRenderer.invoke('login:do', { username: username, password: password, captcha: captcha || null });
  },
  refreshCaptcha: function (username) {
    return ipcRenderer.invoke('login:captcha-refresh', username || null);
  },
  windowCount: function () { return ipcRenderer.invoke('windows:count'); },
  getSettings: function () { return ipcRenderer.invoke('settings:get'); },
  saveSettings: function (value) { return ipcRenderer.invoke('settings:save', value); },
  settingsRuntime: function () { return ipcRenderer.invoke('settings:runtime'); },
  pickVectorDir: function () { return ipcRenderer.invoke('settings:pick-vector-dir'); },
  flashStatus: function () { return ipcRenderer.invoke('flash:status'); },
  resStatus: function () { return ipcRenderer.invoke('res:status'); },
  resUpdate: function () { return ipcRenderer.invoke('res:update'); },
  onResProgress: function (cb) {
    ipcRenderer.on('res:progress', function (e, p) { cb(p); });
  },
  onWindowsChanged: function (cb) {
    ipcRenderer.on('windows:changed', function (e, n) { cb(n); });
  },
  minimizeToTray: function () { return ipcRenderer.invoke('app:minimize-to-tray'); },
  quitApp: function () { return ipcRenderer.invoke('app:quit'); },
  onTrayLoginEvent: function (cb) {
    ipcRenderer.on('tray:login-event', function (e, p) { cb(p); });
  }
});
