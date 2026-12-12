'use strict';

// Offline regression: no credentials, game servers or paid model requests.
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { createDailyAgentBridge } = require('../src/daily-agent-bridge');
const flashJson = require('../src/flash-json');
const { dispatchKnowledge } = require('../src/game-session-bridge');
const { createLocalKnowledgeStore } = require('../src/local-knowledge');

const flush = () => new Promise(resolve => setImmediate(resolve));
function harness(overrides) {
  const state = { calls: [], replies: [], statuses: [], logs: [], timers: [], fetches: [] };
  const options = Object.assign({
    invoke: async payload => { state.calls.push(payload); return { ok: true, count: 1 }; },
    callResult: (kind, id, text) => { state.replies.push({ kind, id, text, value: flashJson.parse(text) }); return true; },
    status: value => state.statuses.push(value),
    log: text => state.logs.push(text),
    schedule: (ms, callback) => {
      const timer = { ms, callback, canceled: false };
      state.timers.push(timer);
      return () => { timer.canceled = true; };
    },
    fetch: async (route, init) => {
      state.fetches.push({ route, init });
      return { json: async () => ({ ok: true, count: 2 }) };
    }
  }, overrides);
  state.request = createDailyAgentBridge(options);
  return state;
}
const payload = { kind: 'quiz', action: 'learn', requestId: 'quiz-learn-42-1',
  questionId: 42, question: '中文"题目"\\\n\u0000\b\f',
  choices: ['甲', '乙', '丙', '丁'], answerIndex: 2, source: 'server' };

async function main() {
  let h = harness();
  assert.strictEqual(h.request(JSON.stringify(payload)), true);
  await flush();
  assert.deepStrictEqual(h.calls[0], payload);
  assert.strictEqual(h.replies[0].id, payload.requestId);
  assert.strictEqual(h.replies[0].value.count, 1);
  assert.strictEqual(h.timers[0].ms, 5000);
  assert(h.timers[0].canceled);
  h.timers[0].callback();
  assert.strictEqual(h.replies.length, 1, 'settled timeout cannot deliver again');
  assert.strictEqual(h.fetches.length, 0);
  assert.strictEqual(flashJson.isEncoded(h.replies[0].text), false, 'old hooks receive plain JSON');

  h = harness();
  assert.strictEqual(h.request(flashJson.stringify(payload, true)), true);
  await flush();
  assert.deepStrictEqual(h.calls[0], payload);
  assert.strictEqual(flashJson.isEncoded(h.replies[0].text), true, 'new hooks receive an ASCII envelope');
  assert.deepStrictEqual(flashJson.parse(flashJson.stringify(payload, true)), payload);

  h = harness();
  assert.strictEqual(h.request('hide', 'legacy-id', JSON.stringify({ action: 'resolve', clue: 'fixture' })), true);
  await flush();
  assert.strictEqual(h.calls[0].kind, 'hide');
  assert.strictEqual(h.calls[0].requestId, 'legacy-id');
  assert.strictEqual(h.timers[0].ms, 24000);

  h = harness();
  for (const value of ['{broken', 'myt-json-v1:%', 'null', '[]', '42', '{}', JSON.stringify({ ...payload, action: 'delete' }),
    JSON.stringify({ ...payload, kind: 'pk' })]) assert.strictEqual(h.request(value), false);
  await flush();
  assert.strictEqual(h.calls.length, 0);
  assert.strictEqual(h.timers.length, 0);

  h = harness({ invoke: async () => ({ ok: false, error: 'EACCES' }) });
  h.request(JSON.stringify(payload));
  await flush();
  assert.strictEqual(h.statuses[0].error, 'EACCES');
  assert.strictEqual(h.fetches.length, 0, 'application failure is not a transport failure');

  h = harness({ invoke: async () => { throw new Error('unavailable'); } });
  h.request(JSON.stringify(payload));
  await flush();
  assert(h.fetches[0].route.endsWith('/learn'));
  assert.deepStrictEqual(JSON.parse(h.fetches[0].init.body), payload);
  assert.strictEqual(h.replies[0].value.count, 2);
  assert(h.fetches[0].init.signal.aborted);

  let resolve;
  h = harness({ invoke: () => new Promise(r => { resolve = r; }) });
  h.request(JSON.stringify(payload));
  await flush();
  h.timers[0].callback();
  resolve({ ok: true, count: 1 });
  await flush();
  assert.strictEqual(h.replies.length, 1);
  assert.strictEqual(h.replies[0].value.source, 'timeout');

  let reject;
  h = harness({ invoke: () => new Promise((_, r) => { reject = r; }) });
  h.request(JSON.stringify(payload));
  await flush();
  h.timers[0].callback();
  reject(new Error('late rejection'));
  await flush();
  assert.strictEqual(h.fetches.length, 0, 'no late fallback write after timeout');

  h = harness({ invoke: async () => { throw new Error(); }, fetch: () => new Promise(() => {}) });
  h.request(JSON.stringify(payload));
  await flush();
  h.timers[0].callback();
  assert.strictEqual(h.replies[0].value.ok, false, 'pending HTTP fallback is bounded');

  for (const callResult of [() => false, () => { throw new Error('SWF unavailable'); }]) {
    h = harness({ callResult });
    h.request(JSON.stringify(payload));
    await flush();
    assert.strictEqual(h.statuses[0].ok, false);
    assert(h.statuses[0].error.includes('已写入'));
    assert(h.logs.some(text => text.includes('swfAck=false')));
  }

  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'myt-daily-bridge-'));
  try {
    const events = [];
    const options = { getSettings: () => ({ answerer: { aiAssist: false, vectorStorePath: root } }),
      getModel: () => { throw new Error('must not call model'); },
      log: (event, value) => events.push({ event, value }) };
    h = harness({ invoke: value => dispatchKnowledge(value, options) });
    h.request(JSON.stringify(payload));
    await flush();
    assert.strictEqual(h.replies[0].value.ok, true);
    assert(events.some(e => e.event === 'knowledge.learn.saved'));
    const result = await dispatchKnowledge({ ...payload, action: 'resolve' }, options);
    assert.strictEqual(result.source, 'local');
    assert.strictEqual(result.answerIndex, 2);
    const again = await dispatchKnowledge(payload, options);
    assert.strictEqual(again.count, 1, 'retries upsert rather than duplicate records');
    assert.strictEqual(createLocalKnowledgeStore(root).status().quizCount, 1);
    assert.strictEqual(JSON.parse(fs.readFileSync(path.join(root, 'maiyatang-knowledge.json'))).records[0].question,
      payload.question, 'control characters survive persistence');

    const blocked = path.join(root, 'not-a-directory');
    fs.writeFileSync(blocked, 'fixture');
    const failure = await dispatchKnowledge(payload, { ...options,
      getSettings: () => ({ answerer: { vectorStorePath: blocked } }) });
    assert.strictEqual(failure.ok, false);
    assert(failure.error.includes('写库失败'));
    assert.strictEqual(failure.requestId, payload.requestId);
    assert.strictEqual(createLocalKnowledgeStore(root).status().count, 1);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
  console.log('[daily-agent-bridge-test] PASS: protocol, timeout, fallback, SWF ack, persistence and failure');
}
main().catch(error => { console.error(error); process.exitCode = 1; });
