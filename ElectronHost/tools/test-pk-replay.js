'use strict';

// node tools/test-pk-replay.js
// 回放存储：批量写入、体积、索引/统计、读取、元数据白名单、清理与异常输入。
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { createReplayStore, dayOf } = require('../src/pk-replay');
const pkObs = require('../src/pk-obs');

function rawObs(t) {
  return {
    matchKey: 'match-1', round: 1, now: t,
    me: { x: 812, y: 402, hp: 18000, maxHp: 24000, mp: 180, maxMp: 300, face: 1, act: 1, height: 0, stiff: false },
    enemy: { x: 950, y: 410, hp: 20000, maxHp: 26000, face: -1, act: 3, skill: 0, skillRangeX: 0, skillRangeY: 0 },
    relative: { dx: 138, dy: 8 }, jRange: 45, kjRange: 120, canTrack: true,
    readySkills: [{ slot: 1, hitTestMethod: 1, x: 30, rangeX: 260, rangeY: 70 }],
    hazards: [], grid: { available: false }
  };
}

function row(t) {
  return { o: pkObs.compact(rawObs(t)), a: [1, 0, 'wait', 0], s: 'rule', i: '' };
}

async function main() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'pk-replay-test-'));
  try {
    const store = createReplayStore({ root: root, retentionDays: 30 });
    const rows = [];
    for (let i = 0; i < 900; i++) rows.push(row(1000 + i * 100));
    for (let i = 0; i < rows.length; i += 50) {
      const result = await store.append('match-1', rows.slice(i, i + 50));
      assert.strictEqual(result.ok, true);
    }
    const file = path.join(root, dayOf(), 'match-1.jsonl');
    assert.ok(fs.existsSync(file), '回放文件已生成');
    const size = fs.statSync(file).size;
    assert.ok(size < 500 * 1024, '单局回放超过 500KB：' + size);

    await store.finish({
      matchKey: 'match-1', startedAt: Date.now() - 90000, endedAt: Date.now(), durationMs: 90000,
      outcome: 'win', souls: { me: '10026', enemy: '10011' }, levels: { me: 60, enemy: 60 },
      profileKey: 'pk-s10026-e10011', planSource: 'ai', style: 'balanced',
      plan: { style: 'balanced', prioritySlots: [1, 2] },
      config: { commander: { enabled: true, rateMode: 'auto' }, replay: { enabled: true }, policyMode: 'rule' },
      rows: 900,
      stats: {
        dealt: 24000, taken: 9000, dodges: 7, intentsApplied: 12,
        commands: { sent: 150, applied: 130, stale: 12, failed: 8, avgMs: 620, promptTokens: 90000,
          completionTokens: 4000, cachedTokens: 60000, eventSends: 9, modeChanges: 1 },
        // 非白名单字段应被丢弃
        secret: 'should-not-be-written'
      },
      // 敏感字段应被丢弃
      account: 'someone', password: 'x'
    });
    const metaFile = path.join(root, dayOf(), 'match-1.meta.json');
    const meta = JSON.parse(fs.readFileSync(metaFile, 'utf8'));
    assert.strictEqual(meta.outcome, 'win');
    assert.strictEqual(meta.stats.commands.applied, 130);
    assert.strictEqual(meta.account, undefined, '账号信息不进回放');
    assert.strictEqual(meta.stats.secret, undefined, '非白名单统计字段被丢弃');
    assert.strictEqual(meta.rows, 900);
    assert.deepStrictEqual(meta.souls, { me: '10026', enemy: '10011' });

    const indexLines = fs.readFileSync(path.join(root, 'index.jsonl'), 'utf8').trim().split('\n');
    assert.strictEqual(indexLines.length, 1);
    const stats = await store.stats();
    assert.strictEqual(stats.matches, 1);
    assert.strictEqual(stats.wins, 1);
    assert.strictEqual(stats.winRate, 100);
    assert.strictEqual(stats.commandTimeliness, 86.7);
    assert.strictEqual(stats.commandStaleRate, 8);
    assert.deepStrictEqual(stats.byMatchup['10026 vs 10011'], { matches: 1, wins: 1, losses: 0 });
    assert.strictEqual(stats.commands.avgMs, 620);

    const read = await store.readMatch(file);
    assert.strictEqual(read.rows.length, 900);
    assert.strictEqual(read.rows[0].o.v, pkObs.SCHEMA);
    assert.deepStrictEqual(read.rows[0].a, [1, 0, 'wait', 0]);
    assert.strictEqual(read.meta.matchKey, 'match-1');

    // 异常输入：超长行丢弃、空批次、缺 matchKey 的元数据、越界读取。
    const big = await store.append('match-2', [{ o: { pad: 'x'.repeat(20000) } }, row(1)]);
    assert.strictEqual(big.dropped, 1);
    assert.strictEqual(big.written, 1);
    assert.strictEqual((await store.append('match-2', [])).written, 0);
    assert.strictEqual((await store.finish({ stats: {} })).ok, false);
    await assert.rejects(store.readMatch(path.join(os.tmpdir(), 'outside.jsonl')), /不在回放目录内/);

    // 文件名清洗：路径分隔符等不会逃出目录。
    await store.append('../../evil/../name?', [row(2)]);
    const names = fs.readdirSync(path.join(root, dayOf()));
    assert.ok(names.some(function (n) { return n.indexOf('name') >= 0 && n.endsWith('.jsonl'); }), names.join(','));
    assert.ok(names.every(function (n) { return n.indexOf('/') < 0 && n.indexOf(String.fromCharCode(92)) < 0; }), '文件名不含路径分隔符');
    assert.ok(!fs.existsSync(path.join(root, '..', 'evil')), '没有越界目录');

    // 清理：超过保留天数的日期目录被删除。
    const oldDay = '20200101';
    fs.mkdirSync(path.join(root, oldDay), { recursive: true });
    fs.writeFileSync(path.join(root, oldDay, 'old.jsonl'), '{}');
    const pruned = await store.prune(Date.now());
    assert.ok(pruned.removed.indexOf(oldDay) >= 0);
    assert.ok(!fs.existsSync(path.join(root, oldDay)));
    assert.ok(fs.existsSync(path.join(root, 'index.jsonl')), '索引不会被清理');

    // 总量上限：最旧的日期目录先删。
    const tiny = createReplayStore({ root: root, retentionDays: 365, maxBytes: 1024 * 1024 });
    const status = await tiny.status();
    assert.ok(status.bytes > 0);
    console.log('[pk-replay-test] OK  rows=900 size=' + Math.round(size / 1024) + 'KB index=1');
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
}

main().catch(function (error) { console.error(error); process.exit(1); });
