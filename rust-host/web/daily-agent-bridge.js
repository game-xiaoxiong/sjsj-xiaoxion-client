'use strict';

const flashJson = require('./flash-json');

// Keep transport/timeout settlement testable without a game account or a model call.
function createDailyAgentBridge(options) {
  return function (kind, requestId, payloadText) {
    let payload;
    const wireText = String(arguments.length <= 1 ? kind : payloadText);
    const encoded = flashJson.isEncoded(wireText);
    try {
      payload = flashJson.parse(wireText);
      if (!payload || typeof payload !== 'object' || Array.isArray(payload)) throw new Error('object required');
      if (arguments.length <= 1) {
        kind = payload.kind;
        requestId = payload.requestId;
      }
      if ((kind !== 'quiz' && kind !== 'hide') || typeof requestId !== 'string' || !requestId
        || (payload.action && payload.action !== 'resolve' && payload.action !== 'learn')) {
        throw new Error('invalid routing fields');
      }
    } catch (_) {
      options.log('request-invalid: JSON object, kind, requestId and action required');
      return false;
    }
    payload.kind = kind;
    payload.requestId = requestId;
    const action = payload.action || 'resolve';
    const route = '/www_sjsj/myt/launcher/knowledge/' + action;
    const waitMs = action === 'learn' ? 5000 : 24000;
    let settled = false;
    let cancelTimer;
    let controller;
    const deliver = function (result) {
      if (settled) return;
      settled = true;
      if (cancelTimer) cancelTimer();
      if (controller) controller.abort();
      let delivered = false;
      try { delivered = options.callResult(kind, requestId, flashJson.stringify(result, encoded)) !== false; }
      catch (_) { options.log('swf-result-threw kind=' + kind + ' id=' + requestId); }
      options.log('deliver kind=' + kind + ' action=' + action + ' id=' + requestId
        + ' ok=' + !!result.ok + ' swfAck=' + delivered);
      options.status({
        kind: kind, requestId: requestId, action: action,
        ok: !!result.ok && delivered,
        source: String(result.source || ''),
        answerIndex: Number(result.answerIndex) || 0,
        recordCount: Number(result.count) || 0,
        error: delivered ? String(result.error || '').slice(0, 100)
          : (result.ok && action === 'learn' ? '本地已写入，但SWF未确认' : 'SWF回调失败，请检查桥接日志')
      });
    };
    options.log('request-enter kind=' + kind + ' action=' + action + ' id=' + requestId);
    cancelTimer = options.schedule(waitMs, function () {
      deliver({ ok: false, source: 'timeout', error: '主控板响应超时（' + waitMs / 1000 + 's）' });
    });
    Promise.resolve().then(function () {
      return options.invoke(payload);
    }).then(function (result) {
      if (!result || typeof result.ok !== 'boolean') throw new Error('invalid IPC response');
      return result;
    }).catch(function () {
      // A late IPC rejection must not start another write after the attempt timed out.
      if (settled) return null;
      options.log('ipc-rejected-http-fallback kind=' + kind + ' id=' + requestId);
      controller = new AbortController();
      return options.fetch(route, {
        method: 'POST', headers: { 'content-type': 'application/json' },
        cache: 'no-store', body: JSON.stringify(payload), signal: controller.signal
      }).then(function (response) { return response.json(); }).then(function (result) {
        if (!result || typeof result.ok !== 'boolean') throw new Error('invalid HTTP response');
        return result;
      });
    }).catch(function () {
      return { ok: false, source: 'transport', error: '主控板连接失败，请检查本地服务' };
    }).then(function (result) {
      if (!settled) deliver(result);
    });
    return true;
  };
}

module.exports = { createDailyAgentBridge: createDailyAgentBridge };
