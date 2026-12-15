// preload-inject.js —— 由本地代理注入到改写后的 game.html。
// 作用：
//   1. 加载 electron-shim.js（提供 require/process/ipcRenderer 桩）；
//   2. 用最小 CommonJS 加载器把 pk-*.js / game-session-bridge.js / game-menu.js 跑起来；
//   3. 配置 Ruffle（已由代理注入 <script src="/assets/ruffle/ruffle.js">）自动播放 SWF；
//   4. 注入 PK AI（game-preload.js 的观察/决策/命令链路）与底部菜单条（game-menu.js）。
//
// 由于游戏窗经本地逆代理同源加载，/assets/* 与页面同源，脚本可自由注入。

(function () {
  'use strict';

  // --- 最小 CommonJS 加载器：fetch + eval + 缓存，支持按依赖递归加载 ---
  var REG = window.__mytModules = window.__mytModules || {};
  var LOADING = {};

  function load(name) {
    if (REG[name]) return REG[name].exports;
    if (LOADING[name]) throw new Error('circular dep: ' + name);
    LOADING[name] = true;
    var url = '/assets/' + name + '.js';
    var code = null;
    var xhr = new XMLHttpRequest();
    xhr.open('GET', url, false); // 同步取（模块加载期）
    xhr.send();
    if (xhr.status === 200) code = xhr.responseText;
    if (!code) { delete LOADING[name]; return undefined; }

    var m = { id: name, exports: {} };
    REG[name] = m;
    var require_ = window.require;
    var fn = new Function('module', 'exports', 'require', code + '\n//# sourceURL=' + url);
    try {
      fn(m, m.exports, require_);
    } finally {
      delete LOADING[name];
    }
    return m.exports;
  }
  window.__mytLoadModule = load;

  // --- 引导 ---
  function bootstrap() {
    // 把父窗口 __mytSession（登录 cookie / proxyPort）带到本页
    try {
      if (!window.__mytSession && window.parent && window.parent.__mytSession) {
        window.__mytSession = window.parent.__mytSession;
      }
    } catch (e) { /* 跨源时忽略 */ }

    // 设置（由 Rust 端注入到父窗口，这里读取）
    try {
      if (window.parent && window.parent.__mytSettings && window.__mytAISetSettings) {
        window.__mytAISetSettings(window.parent.__mytSettings);
      }
    } catch (e) { /* ignore */ }

    // 先加载 electron-shim（若代理没单独注入）
    if (!window.require) {
      try { load('electron-shim'); } catch (e) {}
    }

    // AI 模块（懒加载：game-session-bridge require 到 pk-* 会自动拉取）
    try { load('game-session-bridge'); } catch (e) { console.error('gsb load fail', e); }
    try { load('pk-ai-bridge'); } catch (e) {}
    try { load('ai-bridge'); } catch (e) {}

    // PK AI 观察/决策/命令链路 + 底部菜单条
    try { load('game-menu'); } catch (e) {}
    try { load('game-preload'); } catch (e) {}

    // Ruffle polyfill：自动把 <object>/<embed>/<param> 的 SWF 交给 Ruffle 播放
    if (window.RufflePlayer && window.RufflePlayer.newest) {
      var ruffle = window.RufflePlayer.newest();
      ruffle.config = ruffle.config || {};
      ruffle.config.autoplay = 'on';
      ruffle.config.unmuteOverlay = 'hidden';
      ruffle.config.polyfills = true;
      ruffle.config.warnOnUnsupportedContent = false;
      // Ruffle 的 polyfill 会接管页面内已有 SWF 标签
      if (ruffle.polyfill) ruffle.polyfill();
    }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', bootstrap);
  } else {
    bootstrap();
  }
})();
