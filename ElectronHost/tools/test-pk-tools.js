'use strict';

// node tools/test-pk-tools.js
// 回放统计/评测 CLI：真实写一场回放后跑 stats / verify / policy，并验证篡改行会被发现。
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const childProcess = require('child_process');
const { createReplayStore } = require('../src/pk-replay');
const pkObs = require('../src/pk-obs');
const { verifyRow } = require('./pk-replay-stats');
const { evaluateRows } = require('./pk-eval');

function raw(t) {
  return {
    matchKey: 'cli-match', round: 1, now: t,
    me: { x: 500, y: 300, hp: 1000, maxHp: 1000, mp: 100, maxMp: 100, face: 1, act: 1, height: 0, stiff: false },
    enemy: { x: 540, y: 300, hp: 900, maxHp: 1000, face: -1, act: 1, skill: 0, skillRangeX: 0, skillRangeY: 0 },
    relative: { dx: 40, dy: 0 }, jRange: 45, kjRange: 120, canTrack: true,
    readySkills: [{ slot: 1, hitTestMethod: 1, x: 30, rangeX: 260, rangeY: 70 }],
    hazards: [], grid: { available: false }
  };
}

function run(args) {
  const result = childProcess.spawnSync(process.execPath, args, { encoding: 'utf8', timeout: 30000 });
  assert.strictEqual(result.status, 0, (result.stderr || '') + (result.stdout || ''));
  return result.stdout;
}

async function main() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'pk-tools-'));
  try {
    const store = createReplayStore({ root: root });
    const rows = [];
    for (let i = 0; i < 40; i++) {
      rows.push({ o: pkObs.compact(raw(1000 + i * 100)), a: [0, 0, i % 3 === 0 ? 'j' : 'wait', 0], s: 'rule', i: 'press' });
    }
    await store.append('cli-match', rows);
    await store.finish({ matchKey: 'cli-match', endedAt: Date.now(), durationMs: 60000, outcome: 'loss',
      souls: { me: '10026', enemy: '10011' }, rows: rows.length,
      stats: { dealt: 3000, taken: 5000, commands: { sent: 40, applied: 30, stale: 5, failed: 5, avgMs: 700,
        promptTokens: 20000, completionTokens: 1000, cachedTokens: 15000 } } });

    const statsJson = JSON.parse(run([path.join(__dirname, 'pk-replay-stats.js'), '--dir', root, '--json']));
    assert.strictEqual(statsJson.matches, 1);
    assert.strictEqual(statsJson.losses, 1);
    assert.strictEqual(statsJson.commandTimeliness, 75);

    const verify = JSON.parse(run([path.join(__dirname, 'pk-replay-stats.js'), '--dir', root, '--verify']));
    assert.strictEqual(verify.matches, 1);
    assert.strictEqual(verify.rows, 40);
    assert.deepStrictEqual(verify.problems, []);

    // 直接按回放目录结构定位文件，避免依赖日期目录名。
    const day = fs.readdirSync(root).filter(function (n) { return /^\d{8}$/.test(n); })[0];
    const matchFile = path.join(root, day, 'cli-match.jsonl');
    assert.ok(fs.existsSync(matchFile), matchFile);

    const policy = JSON.parse(run([path.join(__dirname, 'pk-eval.js'), 'policy', '--file', matchFile, '--json']));
    assert.strictEqual(policy.rows, 40);
    assert.strictEqual(policy.violations, 0);
    assert.strictEqual(policy.allowedRate, 100);
    assert.ok(policy.obsBytes > 0 && policy.avgObsBytes > 0);

    // 篡改一行：技能槽 6 不在可用列表里 → 校验与评测都应报越权。
    const tampered = Object.assign({}, rows[1], { a: [0, 0, 'skill', 6] });
    assert.ok(verifyRow(tampered, 0).length > 0);
    const bad = evaluateRows([tampered]);
    assert.strictEqual(bad.violations, 1);
    assert.strictEqual(bad.reasons['skill-6-unavailable'], 1);

    console.log('[pk-tools-test] OK  stats/verify/policy');
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
}

main().catch(function (error) { console.error(error); process.exit(1); });
