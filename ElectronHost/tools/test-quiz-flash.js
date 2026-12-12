'use strict';

// node_modules/.bin/electron tools/test-quiz-flash.js
// Offline, real PPAPI/SWF11 regression. Builds only a temporary fixture SWF.
const { ipcRenderer } = require('electron');
if (process.type === 'renderer') {
  const { createDailyAgentBridge } = require('../src/daily-agent-bridge');
  window.mytDailyAgentRequest = createDailyAgentBridge({
    invoke: payload => ipcRenderer.invoke('smoke-knowledge', payload),
    fetch: () => Promise.reject(new Error('HTTP fallback not expected')),
    callResult: (kind, id, json) => document.getElementById('fixture').mytDailyAgentResult(kind, id, json),
    status: value => ipcRenderer.send('smoke-status', value),
    log: text => ipcRenderer.send('smoke-log', text),
    schedule: (ms, fn) => { const id = setTimeout(fn, ms); return () => clearTimeout(id); }
  });
  window.mytSmokeLearnResult = json => ipcRenderer.send('smoke-learned', JSON.parse(json));
} else {
  const { app, BrowserWindow, ipcMain } = require('electron');
  const assert = require('assert');
  const fs = require('fs');
  const path = require('path');
  const os = require('os');
  const http = require('http');
  const { spawnSync } = require('child_process');
  const flash = require('../src/flash');
  const flashJson = require('../src/flash-json');
  const { dispatchKnowledge } = require('../src/game-session-bridge');
  const { createLocalKnowledgeStore } = require('../src/local-knowledge');
  const plugin = flash.resolveFlashPath();
  assert(plugin, 'Flash PPAPI plugin not found');
  app.commandLine.appendSwitch('ppapi-flash-path', plugin);
  app.commandLine.appendSwitch('ppapi-flash-version', flash.resolveFlashVersion(plugin));
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'myt-quiz-flash-'));
  app.setPath('userData', path.join(root, 'profile'));
  let server;
  let win;
  const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
  async function main() {
    const sdk = process.env.FLEX_SDK || path.join(process.env.USERPROFILE || os.homedir(), 'SDKs', 'flex416');
    const player = process.env.PLAYERGLOBAL || path.join(path.dirname(sdk), 'playerglobal32_0.swc');
    const swf = path.join(root, 'quiz-smoke.swf');
    const compiled = spawnSync(process.env.MYT_TEST_JAVA || 'java', ['-Dflexlib=' + path.join(sdk, 'frameworks'),
      '-jar', path.join(sdk, 'lib', 'mxmlc.jar'), '-load-config=',
      '-source-path+=' + path.resolve(__dirname, '../src/hook'),
      '-external-library-path+=' + player, '-swf-version=11', '-debug=false', '-optimize=true',
      '-output=' + swf, path.join(__dirname, 'fixtures', 'QuizBridgeSmoke.as')], { encoding: 'utf8' });
    assert.strictEqual(compiled.status, 0, String(compiled.error || '') + compiled.stdout + compiled.stderr);
    assert.strictEqual(fs.readFileSync(swf)[3], 11);
    const settings = { answerer: { aiAssist: false, vectorStorePath: path.join(root, 'knowledge') } };
    const events = [];
    ipcMain.handle('smoke-knowledge', (_, payload) => dispatchKnowledge(payload, {
      getSettings: () => settings,
      getModel: () => { throw new Error('model calls forbidden'); },
      log: (event, value) => events.push({ event, value })
    }));
    ipcMain.on('smoke-log', (_, text) => console.log('[flash-bridge] ' + text));
    server = http.createServer((req, res) => {
      if (req.url === '/quiz-smoke.swf') {
        res.writeHead(200, { 'content-type': 'application/x-shockwave-flash' });
        res.end(fs.readFileSync(swf));
      } else if (req.url === '/') {
        res.writeHead(200, { 'content-type': 'text/html' });
        res.end('<!doctype html><title>Offline SWF11 quiz bridge</title>'
          + '<h2>Offline Flash quiz learning regression</h2>'
          + '<object id="fixture" type="application/x-shockwave-flash" data="/quiz-smoke.swf" width="700" height="180">'
          + '<param name="allowScriptAccess" value="always"></object>');
      } else { res.writeHead(404); res.end(); }
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    await app.whenReady();
    win = new BrowserWindow({ width: 760, height: 320, webPreferences: {
      plugins: true, nodeIntegration: false, contextIsolation: false, preload: __filename
    } });
    const wc = win.webContents;
    wc.on('console-message', (_, level, message) => console.log('[flash-console] ' + level + ' ' + message));
    await win.loadURL('http://127.0.0.1:' + server.address().port + '/');
    const deadline = Date.now() + 20000;
    let ready = false;
    while (Date.now() < deadline) {
      ready = await wc.executeJavaScript('typeof document.getElementById("fixture").mytCodecTests === "function"');
      if (ready) break;
      await delay(100);
    }
    assert(ready, 'Flash fixture did not register ExternalInterface callbacks');
    console.log('[quiz-flash-test] callbacks ready; running codec/state cases');
    const codec = JSON.parse(await wc.executeJavaScript('document.getElementById("fixture").mytCodecTests()'));
    console.log('[quiz-flash-test] codec/state passed; testing JS/AS3 string roundtrip');
    assert.strictEqual(codec.ok, true);
    assert.strictEqual(codec.nativeError, 1065, 'fixture must reproduce the original native JSON failure');
    assert.strictEqual(codec.nativeParseError, 1065, 'the old acknowledgement parser must also reproduce 1065');
    assert.strictEqual(codec.controlRoundTrip, true);
    assert.strictEqual(codec.stateTests, true);
    const text = '中文"\\\n\r\t\b\f\u0000\u001f  😀';
    const sample = { text, array: [null, true, false, -12.5e3, { count: 3 }] };
    const roundTrip = flashJson.parse(await wc.executeJavaScript(
      'document.getElementById("fixture").mytJsonRoundTrip(' + JSON.stringify(flashJson.stringify(sample, true)) + ')'));
    assert.deepStrictEqual(roundTrip, sample);
    let timer;
    const learned = new Promise((resolve, reject) => {
      timer = setTimeout(() => reject(new Error('SWF learn acknowledgement timed out')), 10000);
      ipcMain.once('smoke-learned', (_, result) => resolve(result));
    });
    const payload = { kind: 'quiz', action: 'learn', requestId: 'offline-final-question',
      questionId: 4242, question: '学习回写测试 ' + text,
      choices: ['甲', '乙', '丙', '丁'], answerIndex: 2, source: 'server' };
    try {
      const accepted = await wc.executeJavaScript(
        'document.getElementById("fixture").mytStartLearn(' + JSON.stringify(flashJson.stringify(payload, true)) + ')');
      assert.strictEqual(accepted, true);
      const result = await learned;
      assert.strictEqual(result.saved, true);
      assert.strictEqual(result.accepted, true);
      assert.strictEqual(result.result.count, 1);
      assert(events.some(e => e.event === 'knowledge.learn.saved'));
      const store = createLocalKnowledgeStore(settings.answerer.vectorStorePath);
      assert.strictEqual(store.status().quizCount, 1);
      const resolved = await dispatchKnowledge({ ...payload, action: 'resolve' }, {
        getSettings: () => settings, getModel: () => null
      });
      assert.strictEqual(resolved.source, 'local');
      assert.strictEqual(resolved.answerIndex, 2);
      // Let the plugin paint the acknowledged state before capturing its surface.
      await delay(300);
      const screenshot = path.join(os.tmpdir(), 'myt-quiz-flash-pass.png');
      fs.writeFileSync(screenshot, (await wc.capturePage()).toPNG());
      console.log('[quiz-flash-test] PASS ' + JSON.stringify({ nativeError: codec.nativeError,
        nativeParseError: codec.nativeParseError, invalidCases: codec.invalidCases, stateTests: codec.stateTests,
        persisted: store.status().quizCount, source: resolved.source, plugin, screenshot }));
    } finally { clearTimeout(timer); }
  }
  main().catch(error => { console.error('[quiz-flash-test] FAIL', error); process.exitCode = 1; })
    .finally(async () => {
      if (win && !win.isDestroyed()) win.destroy();
      if (server) await new Promise(resolve => server.close(resolve));
      // Electron holds its profile until exit; remove it only after the process closes.
      fs.rmSync(path.join(root, 'knowledge'), { recursive: true, force: true });
      try { fs.unlinkSync(path.join(root, 'quiz-smoke.swf')); } catch (_) {}
      app.exit(process.exitCode || 0);
    });
}
