'use strict';

// Page probe scripts (ported from GameWindowController.swift, adjusted for the
// Electron host). Each returns a JSON string so the main process can log it.

// Runs in the TOP window (the iframe wrapper document).
const topProbeJS = `
(function(){
  try {
    var out = {
      t: Date.now(),
      url: (location.href || '').slice(0, 140),
      vis: document.visibilityState,
      hidden: document.hidden,
      ready: document.readyState
    };
    try {
      var f = document.getElementById('gf');
      if (f) {
        var r = f.getBoundingClientRect();
        out.iframe = { src: (f.src || '').slice(0, 140), w: Math.round(r.width), h: Math.round(r.height) };
        try { out.iframeDoc = !!f.contentDocument; } catch (e) { out.iframeCrossOrigin = true; }
      } else {
        out.iframe = null;
      }
    } catch (e) { out.iframeErr = String(e); }
    out.flash = (function(){
      var r = { plugins: [], mime: 'unknown', ua: navigator.userAgent };
      try {
        for (var i = 0; i < navigator.plugins.length; i++) {
          var p = navigator.plugins[i];
          r.plugins.push(p.name + (p.filename ? '@' + p.filename : ''));
        }
      } catch (e) { r.pluginsErr = String(e); }
      try {
        var m = navigator.mimeTypes['application/x-shockwave-flash'];
        r.mime = m ? ((m.enabledPlugin && m.enabledPlugin.name) || 'present') : 'none';
      } catch (e) { r.mimeErr = String(e); }
      return r;
    })();
    return JSON.stringify(out);
  } catch (e) { return JSON.stringify({ err: String(e) }); }
})();
`;

// Runs INSIDE the game.html iframe frame (page state).
const gameProbeJS = `
(function(){
  function rect(el){
    try {
      var r = el.getBoundingClientRect();
      return { w: Math.round(r.width), h: Math.round(r.height), x: Math.round(r.x), y: Math.round(r.y) };
    } catch (e) { return null; }
  }
  function info(sel){
    var els = document.querySelectorAll(sel);
    var out = [];
    for (var i = 0; i < els.length && i < 3; i++){
      out.push({
        tag: els[i].tagName,
        id: els[i].id || '',
        style: (els[i].getAttribute('style') || '').slice(0, 80),
        rect: rect(els[i])
      });
    }
    return out;
  }
  try {
    var panic = document.querySelector('#panic');
    return JSON.stringify({
      frame: 'game',
      url: (location.href || '').slice(0, 140),
      t: Date.now(),
      ready: document.readyState,
      ruffle: typeof window.RufflePlayer,
      flash: !!document.getElementById('flashContent'),
      flashDisplay: (function(){ var e = document.getElementById('flashContent'); return e ? getComputedStyle(e).display : null; })(),
      objects: document.querySelectorAll('object,embed').length,
      players: info('object,embed,ruffle-player'),
      swfEl: (function(){
        var e = document.getElementById('Loading');
        if (!e) return null;
        return { tag: e.tagName, w: e.offsetWidth, h: e.offsetHeight, type: e.type || e.getAttribute('type') };
      })(),
      panic: panic ? (panic.innerText || '').slice(0, 200) : null,
      docCookies: (function(){ try { return document.cookie; } catch (e) { return 'ERR:' + e; } })(),
      resources: (function(){
        try {
          var es = performance.getEntriesByType('resource') || [];
          var out = [];
          var from = es.length > 15 ? es.length - 15 : 0; // only walk the tail
          for (var i = from; i < es.length; i++){
            var n = es[i].name || '';
            out.push({ n: n.slice(-120), d: Math.round(es[i].duration), status: es[i].responseStatus || 0 });
          }
          return out;
        } catch (e) { return String(e); }
      })(),
      bodyHTML: (document.body && document.body.innerHTML || '').slice(0, 400)
    });
  } catch (e) { return JSON.stringify({ err: String(e) }); }
})();
`;

// Lightweight liveness probe inside the game frame. Calls the SWF's exported
// GetLogoutTip() callback (see js/logout_tip.js): if Flash is running the call
// returns, if the plugin is dead/absent it throws.
const gameLivenessJS = `
(function(){
  var out = { t: Date.now(), hidden: document.hidden, ready: document.readyState, url: (location.href || '').slice(0, 140) };
  try {
    out.swfEl = !!document['Loading'] || !!document.getElementById('Loading');
    out.cbReady = !!window.logoutTipCallbackReady; // set by logout_tip.js when the SWF registers
    var swf = document['Loading'] || document.getElementById('Loading');
    if (swf && typeof swf.GetLogoutTip === 'function') {
      var tip = swf.GetLogoutTip();
      out.alive = true;
      out.tip = (tip === null || tip === undefined) ? null : String(tip).slice(0, 60);
    } else {
      out.alive = false;
      out.why = swf ? ('no GetLogoutTip: ' + (typeof swf.GetLogoutTip)) : 'no element';
    }
  } catch (e) {
    out.alive = false;
    out.err = String(e).slice(0, 120);
  }
  return JSON.stringify(out);
})();
`;

module.exports = { topProbeJS, gameProbeJS, gameLivenessJS };
