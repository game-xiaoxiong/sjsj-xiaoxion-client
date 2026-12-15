// electron-shim.js —— 让 Electron 主进程的 JS 模块（game-preload.js / game-menu.js /
// game-session-bridge.js / pk-*.js）能在 Tauri/WKWebView 页面里直接运行。
//
// 关键点：这些模块用 `require('electron')` 拿到 ipcRenderer 做「主进程通信」。
// 这里把 ipcRenderer 桥接到本页面的 AI 逻辑（ai-bridge.js 的 dispatchIpc），
// 从而避免主进程往返：AI 请求在 webview 内本地处理，反而比 Electron 更快。
//
// 同时提供 require/module/exports 最小 CommonJS 运行时 + path/fs/http/os 桩，
// 让无 Node 的 WKWebView 也能加载这些模块。

(function () {
  'use strict';

  // --- 全局 process 桩（模块里有 process.platform / process.versions 引用） ---
  window.process = {
    platform: 'darwin',
    arch: 'x64',
    env: {},
    versions: { electron: '2.0.0', chrome: 'WKWebView', node: '18.0' },
    argv: [],
    resourcesPath: ''
  };

  // --- 最小 CommonJS 运行时：require 按 id 查注册表（见 preload-inject.js 的 loader） ---
  var registry = window.__mytModules = window.__mytModules || {};

  // 归一化相对路径：'./pk-obs' / '../pk-obs' / 'dir/pk-obs' → 'pk-obs'
  function normalizeId(id) {
    var base = id.replace(/^\.\.?\//, '');
    var slash = base.lastIndexOf('/');
    if (slash >= 0) base = base.slice(slash + 1);
    return base;
  }

  function loadModule(id) {
    id = normalizeId(id);
    if (registry[id]) return registry[id].exports;
    if (id === 'electron') return electronShim();
    if (id === 'path') return pathShim();
    if (id === 'fs') return fsShim();
    if (id === 'os') return osShim();
    if (id === 'http') return httpShim();
    if (id === 'https') return httpShim();
    if (id === 'zlib') return zlibShim();
    if (id === 'crypto') return cryptoShim();
    // 未加载的模块：交给 preload-inject 的 loader 懒加载（fetch + eval）
    if (window.__mytLoadModule) {
      window.__mytLoadModule(id);
      if (registry[id]) return registry[id].exports;
    }
    throw new Error('module not found: ' + id);
  }

  window.require = loadModule;
  // 给每个被加载的模块一个独立的 module/exports
  window.__mytRequireWith = function (id) {
    var m = { id: id, exports: {} };
    var module_ = m;
    var exports_ = m.exports;
    var require_ = loadModule;
    return { module: module_, exports: exports_, require: require_ };
  };

  // --- electron 桩：ipcRenderer 本地路由（不跨进程） ---
  var _aiIpc = null; // 由 ai-bridge.js 注册
  window.__mytSetIpcHandler = function (fn) { _aiIpc = fn; };

  function electronShim() {
    return {
      ipcRenderer: {
        invoke: function (channel, args) {
          if (_aiIpc) return _aiIpc(channel, args);
          return Promise.resolve({ ok: false, error: 'AI IPC not ready' });
        },
        send: function (channel, data) {
          if (_aiIpc) { _aiIpc(channel, data); }
        },
        on: function (channel, cb) {
          // 只订阅 AI 相关事件；主进程事件（tray:login-event 等）在登录窗用 api-bridge
          return window.__TAURI__.event.listen(channel, function (e) { cb(null, e.payload); });
        },
        removeAllListeners: function () {}
      },
      contextBridge: { exposeInMainWorld: function () {} },
      safeStorage: { isEncryptionAvailable: function () { return false; } },
      app: { getPath: function () { return '/tmp'; }, setAppUserModelId: function () {} }
    };
  }

  // --- path 桩（只覆盖 join/dirname/basename/extname） ---
  function pathShim() {
    return {
      join: function () {
        var parts = Array.prototype.slice.call(arguments);
        return parts.filter(Boolean).join('/').replace(/\/{2,}/g, '/');
      },
      dirname: function (p) { return p.slice(0, Math.max(0, p.lastIndexOf('/'))) || '.'; },
      basename: function (p) { return p.slice(p.lastIndexOf('/') + 1); },
      extname: function (p) { var b = p.slice(p.lastIndexOf('/') + 1); var i = b.lastIndexOf('.'); return i < 0 ? '' : b.slice(i); },
      resolve: function () { return Array.prototype.slice.call(arguments).filter(Boolean).join('/'); }
    };
  }

  // --- fs 桩：读打包资源（/assets/*）用 fetch；写用内存 Map（持久化交给 Rust 侧） ---
  var _memFs = {};
  function fsShim() {
    return {
      readFileSync: function (p) {
        if (typeof p !== 'string') return Buffer.from('');
        if (Object.prototype.hasOwnProperty.call(_memFs, p)) return _memFs[p];
        return Buffer.from(''); // 同步读在页面里无法 fetch；AI 数据经游戏数据注入
      },
      writeFileSync: function (p, d) { _memFs[p] = Buffer.from(d); },
      existsSync: function (p) { return Object.prototype.hasOwnProperty.call(_memFs, p); },
      statSync: function () { return { mtimeMs: 0, isFile: function () { return true; }, size: 0 }; },
      mkdirSync: function () {},
      appendFileSync: function () {},
      appendFile: function (p, d, cb) { if (cb) cb(null); },
      copyFileSync: function () {}
    };
  }

  function osShim() {
    return { tmpdir: function () { return '/tmp'; } };
  }

  // --- http 桩：基于 fetch（AI 桥/上游模型调用走这里） ---
  function httpShim() {
    function req(opts, cb) {
      var url = typeof opts === 'string' ? opts : (opts.host ? 'http://' + opts.host + (opts.path || '') : opts.href || '');
      var method = (opts.method || 'GET').toUpperCase();
      var headers = opts.headers || {};
      var body = opts.body;
      var req = {
        write: function (b) { body = body ? body + b : b; },
        end: function () { doFetch(); },
        setTimeout: function () {},
        destroy: function () {}
      };
      function doFetch() {
        fetch(url, { method: method, headers: headers, body: method === 'GET' || method === 'HEAD' ? undefined : body })
          .then(function (r) {
            return r.text().then(function (text) {
              var res = {
                statusCode: r.status,
                headers: {},
                setEncoding: function () {},
                on: function (ev, fn) {
                  if (ev === 'data') fn(text);
                  if (ev === 'end') setTimeout(function () {}, 0);
                },
                pipe: function () {}
              };
              r.headers.forEach(function (v, k) { res.headers[k] = v; });
              if (cb) cb(res);
            });
          })
          .catch(function () { if (req.onerror) req.onerror(new Error('fetch failed')); });
      }
      return req;
    }
    var Agent = function () {};
    return {
      request: function (opts, cb) { return req(opts, cb); },
      get: function (opts, cb) { return req(Object.assign({}, typeof opts === 'string' ? {} : opts, { method: 'GET' }), cb); },
      Agent: Agent,
      STATUS_CODES: {}
    };
  }

  function zlibShim() {
    return { gunzipSync: function (b) { return b; }, inflateSync: function (b) { return b; } };
  }

  function cryptoShim() {
    return {
      randomBytes: function (n) { var a = new Uint8Array(n); crypto.getRandomValues(a); return a; },
      createHash: function () { return { update: function () { return this; }, digest: function () { return new Uint8Array(16); } }; },
      createCipheriv: function () { return { update: function (b) { return b; }, final: function () { return new Uint8Array(0); } }; }
    };
  }

  // Buffer 桩（game-session-bridge / pk-* 可能用到）
  if (!window.Buffer) {
    window.Buffer = {
      from: function (v) { return typeof v === 'string' ? new TextEncoder().encode(v) : v; },
      concat: function (arr) { var t = arr.map(function (a) { return new Uint8Array(a); }); var n = t.reduce(function (s, a) { return s + a.length; }, 0); var o = new Uint8Array(n); var i = 0; t.forEach(function (a) { o.set(a, i); i += a.length; }); return o; },
      isBuffer: function () { return false; },
      alloc: function (n) { return new Uint8Array(n); },
      byteLength: function (s) { return new TextEncoder().encode(s).length; }
    };
  }
})();
