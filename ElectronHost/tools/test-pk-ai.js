'use strict';

// Actual protocol integration: Flash-style same-origin URLs -> Electron proxy
// -> real Python trainer -> returned keys and persisted telemetry/model.
const assert = require('assert');
const http = require('http');
const fs = require('fs');
const os = require('os');
const path = require('path');
const childProcess = require('child_process');
const proxy = require('../src/swf-proxy');

function request(port, route, body, method) {
  const data = body === undefined ? null : Buffer.from(typeof body === 'string' ? body : JSON.stringify(body));
  return new Promise(function (resolve, reject) {
    const req = http.request({ hostname: '127.0.0.1', port: port,
      path: 'http://fixture.4399.com/www_sjsj/myt/pk-ai' + route,
      method: method || (data ? 'POST' : 'GET'),
      headers: data ? { 'content-type': 'application/json', 'content-length': data.length } : {} }, function (res) {
      const chunks = [];
      res.on('data', function (chunk) { chunks.push(chunk); });
      res.on('end', function () {
        try { resolve({ code: res.statusCode, body: JSON.parse(Buffer.concat(chunks).toString()) }); }
        catch (error) { reject(error); }
      });
    });
    req.setTimeout(8000, function () { req.destroy(new Error('test timeout')); });
    req.on('error', reject);
    req.end(data);
  });
}

async function main() {
  const trainerPath = process.argv[2] || path.resolve(__dirname, '../../../sj-source/tools/pk_ai/trainer.py');
  assert.ok(fs.existsSync(trainerPath), 'Python trainer not found: pass its path as the first argument');
  const approvedTemp = process.env.PK_AI_TEST_TEMP || os.tmpdir();
  assert.ok(fs.existsSync(approvedTemp), 'test temp parent missing: ' + approvedTemp);
  const directory = fs.mkdtempSync(path.join(approvedTemp, 'pk-ai-'));
  const python = childProcess.spawn(process.env.PYTHON || 'python',
    ['-u', '-B', trainerPath, '--port', '0', '--models', directory, '--seed', '7'],
    { stdio: ['ignore', 'pipe', 'pipe'] });
  let stderr = '';
  python.stderr.on('data', function (chunk) { stderr += chunk; });
  const originalURL = process.env.MYT_PK_AI_URL;
  try {
    const endpoint = await new Promise(function (resolve, reject) {
      const timeout = setTimeout(function () { reject(new Error('trainer startup timeout: ' + stderr)); }, 8000);
      let stdout = '';
      python.stdout.on('data', function (chunk) {
        stdout += chunk;
        const match = /PK trainer: (http:\/\/127\.0\.0\.1:\d+)/.exec(stdout);
        if (match) { clearTimeout(timeout); resolve(match[1]); }
      });
      python.on('error', function (error) { clearTimeout(timeout); reject(error); });
      python.on('exit', function (code) { clearTimeout(timeout); reject(new Error('trainer exited: ' + code + stderr)); });
    });
    process.env.MYT_PK_AI_URL = endpoint;
    await proxy.start({ log: function () {} });
    const port = proxy.getPort();
    const profile = { soul: 123, name: 'integration fixture, not real Sun Ce data', context: 'hook-test',
      movement: { left: 65, right: 68, up: 87, down: 83, jump: 75 }, skills: [{ key: 74, id: 1 }] };
    const obs = { hp: 1, enemyHP: 1, mp: 1, dx: 50, dy: 0, height: 0, enemyHeight: 0,
      ready: [74], enemySoul: 456, act: 1, enemyAct: 1, skill: 0, enemySkill: 0,
      buffs: [], enemyBuffs: [], clientTime: 100, self: { HP: 1200 }, opponent: { HP: 1000 } };
    const started = await request(port, '/start', { profile: profile, mode: 'train', samples: [obs] });
    assert.strictEqual(started.code, 200);
    assert.ok(started.body.session);
    const session = started.body.session;
    const next = await request(port, '/step', { session: session, observation: obs, samples: [obs] });
    assert.strictEqual(next.code, 200);
    assert.ok(Array.isArray(next.body.keys));
    assert.strictEqual(typeof next.body.holdMs, 'number');
    const end = Object.assign({}, obs, { enemyHP: 0, clientTime: 150 });
    const finished = await request(port, '/finish', { session: session, observation: end,
      result: 'win', actionExecuted: true, samples: [end] });
    assert.strictEqual(finished.body.result, 'win');
    const status = await request(port, '/status');
    assert.strictEqual(status.body[started.body.model].episodes, 1);
    const model = JSON.parse(fs.readFileSync(path.join(directory, started.body.model + '.json')));
    assert.strictEqual(model.profile.name, profile.name);
    assert.ok(Object.keys(model.q).length);
    const batches = fs.readFileSync(path.join(directory, started.body.model + '.telemetry.jsonl'), 'utf8')
      .trim().split('\n').map(function (line) { return JSON.parse(line); });
    assert.strictEqual(batches.length, 3);
    assert.strictEqual(batches[2].samples[0].clientTime, 150);
    assert.strictEqual(batches[0].samples[0].self.HP, 1200);
    assert.strictEqual((await request(port, '/step', '{broken')).code, 400);
    assert.strictEqual((await request(port, '/unknown', {})).code, 404);
    assert.strictEqual((await request(port, '/start', undefined, 'GET')).code, 405);
    assert.strictEqual((await request(port, '/step', 'x'.repeat(2 * 1024 * 1024 + 1))).code, 413);
    process.env.MYT_PK_AI_URL = 'file:///invalid';
    assert.strictEqual((await request(port, '/status')).code, 502);
    assert.strictEqual(proxy.getStats().pass, 0, 'PK telemetry must not leak to the game origin');
    console.log('PASS: real proxy -> Python -> action feedback, model/telemetry persistence, validation and local-only routing');
  } finally {
    proxy.stop();
    if (originalURL === undefined) delete process.env.MYT_PK_AI_URL;
    else process.env.MYT_PK_AI_URL = originalURL;
    if (python.pid && python.exitCode === null) {
      const exited = new Promise(function (resolve) { python.once('exit', resolve); });
      python.kill();
      await exited;
    }
    fs.rmSync(directory, { recursive: true, force: true });
  }
}

main().catch(function (error) { console.error(error); process.exitCode = 1; });
