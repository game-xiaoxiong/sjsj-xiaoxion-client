// ai-bridge.js —— webview 内 AI 宿主。
// 把「主进程 AI」逻辑跑在页面里：
//   1. 游戏 preload 的 ipcRenderer.invoke('game-agent-request', req) → 本地 dispatchIpc
//   2. 本地代理转发的 /www_sjsj/myt/launcher/*、/www_sjsj/myt/pk-ai/* → dispatchHttp
// 依赖已由 preload-inject.js 加载的 game-session-bridge.js / pk-ai-bridge.js 等模块。

(function () {
  'use strict';

  var MODS = window.__mytModules || {};
  function mod(name) { return MODS[name] && MODS[name].exports; }

  var gameSession = mod('game-session-bridge');
  var pkAI = mod('pk-ai-bridge');
  var settings = null; // 由 preload-inject 注入 { getPublic, getRuntimeModel }

  // --- 本地 IPC 路由（game-preload.js 的请求，无需主进程往返） ---
  function dispatchIpc(channel, request) {
    if (channel === 'game-agent-request') {
      if (gameSession && gameSession.dispatchKnowledge) {
        return gameSession.dispatchKnowledge(request || {}, {
          getSettings: function () { return settings ? settings.getPublic() : {}; },
          getModel: function () { return settings ? settings.getRuntimeModel() : null; },
          log: function () {}
        });
      }
      return Promise.resolve({ ok: false, error: 'AI modules not loaded' });
    }
    return Promise.resolve({ ok: false, error: 'unknown channel ' + channel });
  }

  // --- HTTP 路由（本地代理 → eval 到这里） ---
  function dispatchHttp(req) {
    var id = req && req.id;
    var pathname = req && req.path || '';
    var method = (req && req.method || 'GET').toUpperCase();
    var bodyText = req && req.body || '';
    var body = new TextEncoder().encode(bodyText);

    function reply(status, obj) {
      var out = { id: id, status: status, body: JSON.stringify(obj || {}) };
      if (window.__TAURI__ && window.__TAURI__.event) {
        window.__TAURI__.event.emit('myt:ai-response', out);
      } else {
        // 无 Tauri（纯页面调试）：直接回调全局
        if (window.__mytAIResponse) window.__mytAIResponse(out);
      }
    }

    try {
      // 会话 payload（GET /launcher/session）
      if (pathname === '/www_sjsj/myt/launcher/session') {
        var port = (window.__mytSession && window.__mytSession.port) || 0;
        return reply(200, {
          port: port, host: '127.0.0.1', localOnly: true,
          gameWindows: 1, route: '/www_sjsj/myt/launcher/session'
        });
      }
      // pk-ai 路由 → pk-ai-bridge（若加载）或转发
      if (pkAI && pathname.indexOf(pkAI.PREFIX) === 0) {
        var fakeReq = {
          method: method, url: pathname,
          on: function () {}, // 无流式；直接构造结果
          _body: body
        };
        var fakeRes = { writeHead: function (s, h) { fakeRes._status = s; }, end: function (b) { fakeRes._body = b; } };
        pkAI.handle(fakeReq, fakeRes, pathname);
        var st = fakeRes._status || 200;
        var outBody = fakeRes._body || '{}';
        return reply(st, JSON.parse(outBody));
      }
      // launcher 其它 POST 路由 → game-session-bridge.handle（模拟 req/res）
      if (gameSession && pathname.indexOf(gameSession.PREFIX) === 0) {
        var parsed = {};
        try { parsed = JSON.parse(bodyText); } catch (e) {}
        var fsreq = {
          method: method, url: pathname, headers: { host: '127.0.0.1' },
          _json: parsed,
          on: function () {}
        };
        var fsres = { writeHead: function (s, h) { fsres._status = s; }, end: function (b) { fsres._body = b; } };
        var handled = gameSession.handle(fsreq, fsres, pathname, {
          port: (window.__mytSession && window.__mytSession.port) || 0,
          getSettings: function () { return settings ? settings.getPublic() : {}; },
          getModel: function () { return settings ? settings.getRuntimeModel() : null; },
          log: function () {}
        });
        // handle 是同步返回 bool；结果经 fsres 异步回调。这里直接返回已构造结果。
        return reply(fsres._status || 200, fsres._body ? JSON.parse(fsres._body) : { ok: false });
      }
      reply(404, { error: 'unknown route ' + pathname });
    } catch (e) {
      reply(500, { error: String(e && e.message || e) });
    }
  }

  window.__mytAI = { dispatchIpc: dispatchIpc, dispatchHttp: dispatchHttp };
  window.__mytSetIpcHandler(function (channel, args) {
    return dispatchIpc(channel, args);
  });
  // 供 Rust 端在 open_game_window 后注入设置
  window.__mytAISetSettings = function (s) { settings = s; };
})();
