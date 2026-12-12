'use strict';

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const http = require('http');
const EventEmitter = require('events');
const { createSettingsStore } = require('../src/settings-store');
const sessionBridge = require('../src/game-session-bridge');
const swfProxy = require('../src/swf-proxy');

async function run() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'maiyatang-settings-test-'));
  const safeStorage = {
    isEncryptionAvailable: function () { return true; },
    encryptString: function (value) { return Buffer.from('test:' + value); },
    decryptCalls: 0,
    decryptString: function (value) {
      this.decryptCalls++;
      return value.toString('utf8').slice(5);
    }
  };
  let modelServer = null;
  let proxyStarted = false;
  let modelCalls = 0;
  const agentEvents = [];

  try {
    const defaultPath = path.join(root, 'program', 'data', 'vector-db');
    const store = createSettingsStore(root, safeStorage, { defaultVectorStorePath: defaultPath });
    assert.strictEqual(store.getPublic().answerer.vectorStorePath, defaultPath,
      'vector store should default under program data directory');
    // 校场 PK 默认值：指挥自适应、回放开启、策略来源规则。
    assert.deepStrictEqual(store.getPublic().pk, {
      commander: { enabled: true, rateMode: 'auto', eventMinIntervalMs: 250 },
      replay: { enabled: true },
      policyMode: 'rule'
    });
    const result = store.save({
      theme: 'fresh',
      answerer: { aiAssist: true, vectorStorePath: '' },
      agents: { pk: true, quiz: true, dungeon: false },
      activeModelId: 'deepseek-1',
      models: [
        { id: 'deepseek-1', name: 'DeepSeek', provider: 'deepseek',
          baseUrl: 'https://api.deepseek.com/v1', model: 'deepseek-chat', apiKey: 'secret-test-key' },
        { id: 'bad-url', name: 'Rejected', baseUrl: 'file:///etc/passwd', model: 'bad' }
      ]
    });
    assert.strictEqual(result.theme, 'fresh');
    assert.strictEqual(result.answerer.aiAssist, true);
    assert.strictEqual(result.answerer.vectorStorePath, defaultPath);
    assert.strictEqual(result.models.length, 1, 'invalid model URL should be rejected');
    assert.strictEqual(result.models[0].hasApiKey, true);
    // 非法 PK 设置回退默认；合法值保留。
    const savedPk = store.save({
      answerer: { aiAssist: true, vectorStorePath: '' },
      models: [],
      pk: { commander: { enabled: false, rateMode: 'turbo', eventMinIntervalMs: 99999 },
        replay: { enabled: false }, policyMode: 'rl' }
    }).pk;
    assert.deepStrictEqual(savedPk, {
      commander: { enabled: false, rateMode: 'auto', eventMinIntervalMs: 2000 },
      replay: { enabled: false },
      policyMode: 'rule'
    });
    const keptPk = store.save({
      answerer: { aiAssist: true, vectorStorePath: '' },
      models: [],
      pk: { commander: { enabled: true, rateMode: 'hz1', eventMinIntervalMs: 300 },
        replay: { enabled: true }, policyMode: 'bc' }
    }).pk;
    assert.deepStrictEqual(keptPk, {
      commander: { enabled: true, rateMode: 'hz1', eventMinIntervalMs: 300 },
      replay: { enabled: true },
      policyMode: 'bc'
    });
    // 保存设置时未提供 pk 字段：保留已保存的 PK 配置，不清回默认。
    const preserved = store.save({
      answerer: { aiAssist: true, vectorStorePath: '' },
      activeModelId: 'deepseek-1',
      models: [{ id: 'deepseek-1', name: 'DeepSeek', provider: 'deepseek',
        baseUrl: 'https://api.deepseek.com/v1', model: 'deepseek-chat', apiKey: 'secret-test-key' }]
    }).pk;
    assert.deepStrictEqual(preserved, keptPk, '保存其他设置不应重置 PK 配置');
    // 恢复默认，后续用例不受影响。
    store.save({ theme: 'fresh', answerer: { aiAssist: true, vectorStorePath: '' },
      activeModelId: 'deepseek-1',
      models: [{ id: 'deepseek-1', name: 'DeepSeek', provider: 'deepseek',
        baseUrl: 'https://api.deepseek.com/v1', model: 'deepseek-chat', apiKey: 'secret-test-key' }] });
    assert.strictEqual(Object.prototype.hasOwnProperty.call(result.models[0], 'apiKey'), false,
      'renderer must not receive the API key');

    const disk = fs.readFileSync(path.join(root, 'settings.json'), 'utf8');
    assert.ok(disk.indexOf('apiKeyEncrypted') >= 0);
    assert.strictEqual(disk.indexOf('secret-test-key'), -1, 'API key must be encrypted when encryption is available');
    assert.strictEqual(store.getRuntimeModel().model, 'deepseek-chat');
    assert.strictEqual(safeStorage.decryptCalls, 1);
    store.getRuntimeModel();
    assert.strictEqual(safeStorage.decryptCalls, 1, 'runtime key decryption should be cached');

    if (process.platform === 'win32') {
      const dpapiStore = createSettingsStore(path.join(root, 'dpapi'), null);
      const dpapiResult = dpapiStore.save({
        models: [{ id: 'win-key', name: 'Windows protected', baseUrl: 'https://api.example.com/v1',
          model: 'example-chat', apiKey: 'dpapi-test-key' }],
        activeModelId: 'win-key'
      });
      const dpapiDisk = fs.readFileSync(path.join(root, 'dpapi', 'settings.json'), 'utf8');
      assert.ok(dpapiDisk.indexOf('dpapi:') >= 0);
      assert.strictEqual(dpapiDisk.indexOf('dpapi-test-key'), -1);
      assert.strictEqual(dpapiResult.models[0].hasApiKey, true);
    }

    let sessionCode = 0;
    let sessionBody = '';
    const sessionRes = {
      writableEnded: false,
      destroyed: false,
      writeHead: function (code) { sessionCode = code; },
      end: function (body) { sessionBody = body.toString(); this.writableEnded = true; }
    };
    const decryptsBeforeStatus = safeStorage.decryptCalls;
    assert.strictEqual(sessionBridge.handle({ method: 'GET' }, sessionRes, sessionBridge.ROUTE, {
      port: 43821,
      getSettings: store.getPublic,
      getModel: function () { throw new Error('status poll must not decrypt or read private model credentials'); }
    }), true);
    const session = JSON.parse(sessionBody);
    assert.strictEqual(sessionCode, 200);
    assert.strictEqual(session.port, 43821);
    assert.strictEqual(session.agents.pk, true);
    assert.strictEqual(session.agents.quiz, true);
    assert.strictEqual(session.agents.dungeon, true);
    assert.strictEqual(session.model.id, 'deepseek-1');
    assert.strictEqual(JSON.stringify(session).indexOf('secret-test-key'), -1);
    assert.strictEqual(safeStorage.decryptCalls, decryptsBeforeStatus,
      'status polling must not decrypt API keys');

    let receivedAuthorization = '';
    modelServer = http.createServer(function (req, res) {
      receivedAuthorization = req.headers.authorization || '';
      let body = '';
      req.on('data', function (chunk) { body += chunk.toString(); });
      req.on('end', function () {
        const parsed = JSON.parse(body);
        modelCalls++;
        assert.strictEqual(parsed.messages[0].role, 'system');
        res.writeHead(200, { 'content-type': 'application/json' });
        const system = String(parsed.messages[0].content || '');
        const answer = system.indexOf('answerIndex') >= 0
          ? '{"answerIndex":2,"confidence":0.9,"reason":"mock"}'
          : (system.indexOf('躲猫猫') >= 0
            ? '{"answerText":"桃源村西侧的红花","confidence":0.8,"reason":"mock"}'
            : 'PK 建议：观察对方技能后再反击。');
        res.end(JSON.stringify({ choices: [{ message: { content: answer } }] }));
      });
    });
    await new Promise(function (resolve) { modelServer.listen(0, '127.0.0.1', resolve); });
    const modelStore = createSettingsStore(path.join(root, 'agent'), safeStorage);
    modelStore.save({
      answerer: { aiAssist: true, vectorStorePath: path.join(root, 'agent', 'vector-db') },
      agents: { pk: true },
      activeModelId: 'local-model',
      models: [{
        id: 'local-model',
        name: 'Local test',
        baseUrl: 'http://127.0.0.1:' + modelServer.address().port + '/v1',
        model: 'test-chat',
        apiKey: 'local-test-key'
      }]
    });
    const request = new EventEmitter();
    request.method = 'POST';
    request.headers = { origin: 'http://sjsj-client.wanwan4399.com' };
    const chatResponse = new EventEmitter();
    chatResponse.writableEnded = false;
    chatResponse.destroyed = false;
    let chatCode = 0;
    let chatBody = '';
    chatResponse.writeHead = function (code) { chatCode = code; };
    chatResponse.end = function (body) {
      chatBody = body.toString();
      chatResponse.writableEnded = true;
      chatResponse.emit('done');
    };
    const chatDone = new Promise(function (resolve) { chatResponse.once('done', resolve); });
    sessionBridge.handle(request, chatResponse, sessionBridge.CHAT_ROUTE, {
      port: 43821,
      getSettings: modelStore.getPublic,
      getModel: modelStore.getRuntimeModel
    });
    request.emit('data', Buffer.from(JSON.stringify({ agent: 'pk', prompt: '对手一直远程攻击，怎么应对？' })));
    request.emit('end');
    await chatDone;
    const chat = JSON.parse(chatBody);
    assert.strictEqual(chatCode, 200);
    assert.strictEqual(chat.ok, true);
    assert.ok(chat.answer.indexOf('观察对方') >= 0);
    assert.strictEqual(receivedAuthorization, 'Bearer local-test-key');

    async function postBridge(route, payload) {
      const req = new EventEmitter();
      req.method = 'POST';
      req.headers = { origin: 'http://sjsj-client.wanwan4399.com' };
      const res = new EventEmitter();
      res.writableEnded = false;
      res.destroyed = false;
      let status = 0;
      let text = '';
      res.writeHead = function (code) { status = code; };
      res.end = function (body) {
        text = body.toString();
        res.writableEnded = true;
        res.emit('done');
      };
      const done = new Promise(function (resolve) { res.once('done', resolve); });
      sessionBridge.handle(req, res, route, {
        port: 43821,
        getSettings: modelStore.getPublic,
        getModel: modelStore.getRuntimeModel,
        log: function (event, fields) { agentEvents.push({ event: event, fields: fields }); }
      });
      req.emit('data', Buffer.from(JSON.stringify(payload)));
      req.emit('end');
      await done;
      return { status: status, body: JSON.parse(text) };
    }

    const savedQuiz = await postBridge(sessionBridge.KNOWLEDGE_LEARN_ROUTE, {
      kind: 'quiz',
      questionId: 7,
      question: '题库命中测试题：赤壁之战的主将是谁？',
      choices: ['周瑜', '吕布', '关羽', '赵云'],
      answerIndex: 1
    });
    assert.strictEqual(savedQuiz.status, 200);
    const callsBeforeLocal = modelCalls;
    const localQuiz = await postBridge(sessionBridge.KNOWLEDGE_RESOLVE_ROUTE, {
      kind: 'quiz',
      question: '题库命中测试题：赤壁之战的主将是谁？',
      choices: ['周瑜', '吕布', '关羽', '赵云']
    });
    assert.strictEqual(localQuiz.body.source, 'local');
    assert.strictEqual(localQuiz.body.answerIndex, 1);
    assert.strictEqual(modelCalls, callsBeforeLocal, 'local hit should not call the AI provider');

    const learnedHide = await postBridge(sessionBridge.KNOWLEDGE_LEARN_ROUTE, {
      kind: 'hide',
      clue: '躲猫猫本地命中测试：桃源村石桥边的白色蝴蝶',
      type: 2,
      info: 7788,
      answerText: 'type=2;info=7788'
    });
    assert.strictEqual(learnedHide.status, 200);
    const localHide = await postBridge(sessionBridge.KNOWLEDGE_RESOLVE_ROUTE, {
      kind: 'hide',
      clue: '躲猫猫本地命中测试：桃源村石桥边的白色蝴蝶'
    });
    assert.strictEqual(localHide.body.source, 'local');
    assert.strictEqual(localHide.body.info, 7788);

    const aiQuiz = await postBridge(sessionBridge.KNOWLEDGE_RESOLVE_ROUTE, {
      kind: 'quiz',
      question: '没有记录时的 AI mock 问题是什么？',
      choices: ['甲', '乙', '丙', '丁']
    });
    assert.strictEqual(aiQuiz.body.source, 'ai');
    assert.strictEqual(aiQuiz.body.answerIndex, 2);

    const aiHide = await postBridge(sessionBridge.KNOWLEDGE_RESOLVE_ROUTE, {
      kind: 'hide',
      clue: '没有本地记录的躲猫猫 AI mock 提示'
    });
    assert.strictEqual(aiHide.body.source, 'ai');
    assert.ok(aiHide.body.answerText.indexOf('桃源村') >= 0);
    const trace = JSON.stringify(agentEvents);
    assert.ok(trace.indexOf('knowledge.local-hit') >= 0);
    assert.ok(trace.indexOf('knowledge.local-miss') >= 0);
    assert.ok(trace.indexOf('model.start') >= 0);
    assert.ok(trace.indexOf('model.complete') >= 0);
    assert.strictEqual(trace.indexOf('local-test-key'), -1);
    assert.strictEqual(trace.indexOf('题库命中测试题'), -1, 'diagnostic trace should not contain question text');

    const ipcFallback = await sessionBridge.dispatchKnowledge({
      kind: 'quiz',
      question: '题库命中测试题：赤壁之战的主将是谁？',
      choices: ['周瑜', '吕布', '关羽', '赵云']
    }, { getSettings: modelStore.getPublic, getModel: modelStore.getRuntimeModel });
    assert.strictEqual(ipcFallback.source, 'local');
    assert.strictEqual(ipcFallback.answerIndex, 1);

    swfProxy.setSessionProviders(
      modelStore.getPublic,
      modelStore.getRuntimeModel,
      function (event, fields) { agentEvents.push({ event: event, fields: fields }); }
    );
    await swfProxy.start({ log: function () {} });
    proxyStarted = true;
    const dynamicPort = swfProxy.getPort();
    const proxiedSession = await new Promise(function (resolve, reject) {
      http.get({
        hostname: '127.0.0.1',
        port: dynamicPort,
        path: sessionBridge.ROUTE,
        headers: { host: 'sjsj-client.wanwan4399.com' }
      }, function (response) {
        let body = '';
        response.on('data', function (chunk) { body += chunk.toString(); });
        response.on('end', function () {
          try { resolve({ status: response.statusCode, body: JSON.parse(body) }); }
          catch (error) { reject(error); }
        });
      }).on('error', reject);
    });
    assert.strictEqual(proxiedSession.status, 200);
    assert.strictEqual(proxiedSession.body.port, dynamicPort);
    assert.strictEqual(proxiedSession.body.service, 'maiyatang-game-session');
    const callsBeforeProxiedKnowledge = modelCalls;
    const proxiedKnowledge = await new Promise(function (resolve, reject) {
      const body = JSON.stringify({
        kind: 'quiz',
        question: '题库命中测试题：赤壁之战的主将是谁？',
        choices: ['周瑜', '吕布', '关羽', '赵云']
      });
      const request = http.request({
        hostname: '127.0.0.1',
        port: dynamicPort,
        method: 'POST',
        path: sessionBridge.KNOWLEDGE_RESOLVE_ROUTE,
        headers: {
          host: 'sjsj-client.wanwan4399.com',
          origin: 'http://sjsj-client.wanwan4399.com',
          'content-type': 'application/json',
          'content-length': Buffer.byteLength(body)
        }
      }, function (response) {
        let text = '';
        response.on('data', function (chunk) { text += chunk.toString(); });
        response.on('end', function () {
          try { resolve({ status: response.statusCode, body: JSON.parse(text) }); }
          catch (error) { reject(error); }
        });
      });
      request.on('error', reject);
      request.end(body);
    });
    assert.strictEqual(proxiedKnowledge.status, 200);
    assert.strictEqual(proxiedKnowledge.body.source, 'local');
    assert.strictEqual(proxiedKnowledge.body.answerIndex, 1);
    assert.strictEqual(modelCalls, callsBeforeProxiedKnowledge);

    console.log('[settings-test] OK');
  } finally {
    if (proxyStarted) swfProxy.stop();
    if (modelServer) await new Promise(function (resolve) { modelServer.close(resolve); });
    fs.rmSync(root, { recursive: true, force: true });
  }
}

run().catch(function (error) {
  console.error(error.stack || error);
  process.exitCode = 1;
});
