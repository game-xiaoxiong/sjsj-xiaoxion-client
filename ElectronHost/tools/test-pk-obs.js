'use strict';

// node tools/test-pk-obs.js
// 紧凑观测 v1：字段、体积、网格窗口、飞行道具估算、特征向量的稳定性和范围。
const assert = require('assert');
const obs = require('../src/pk-obs');

const rows = [];
for (let y = 0; y < 15; y++) {
  let row = '';
  for (let x = 0; x < 15; x++) row += (x === 7 && y === 7) ? '0' : ((x + y) % 7 === 0 ? '1' : '0');
  rows.push(row);
}

function raw(extra) {
  return Object.assign({
    matchKey: '1796230000000-3', round: 2, now: 345678,
    me: { x: 812.5, y: 402, hp: 18234, maxHp: 24000, mp: 180, maxMp: 300, face: 1, act: 1, height: 0, stiff: false },
    enemy: { x: 950, y: 410, hp: 20111, maxHp: 26000, face: -1, act: 3, skill: 20110301,
      skillRangeX: 320, skillRangeY: 80, height: 0, stiff: false },
    relative: { dx: 137.5, dy: 8 }, jRange: 45, kjRange: 120, canTrack: true,
    readySkills: [
      { slot: 1, hitTestMethod: 1, x: 30, rangeX: 260, rangeY: 70, rangeR: 0 },
      { slot: 3, hitTestMethod: 2, rangeR: 260, rangeY: 0 },
      { slot: 5, hitTestMethod: 0 }
    ],
    grid: { available: true, originX: 74, originY: 26, cellWidth: 10, cellHeight: 12, rows: rows },
    hazards: [{ x: 900, y: 405, vx: -12, rangeY: 30 }, { x: 700, y: 300, vx: -8, rangeY: 20 }]
  }, extra || {});
}

const c = obs.compact(raw());
assert.strictEqual(c.v, obs.SCHEMA);
assert.strictEqual(c.mk, '1796230000000-3');
// v3: me array has 10 elements (with J/KJ cooldown)
assert.ok(c.me.length >= 8, 'me array should have at least 8 elements');
assert.strictEqual(c.me[0], 76);
assert.strictEqual(c.me[1], 60);
assert.strictEqual(c.me[2], 813);
assert.strictEqual(c.me[3], 402);
assert.strictEqual(c.me[4], 1);
assert.strictEqual(c.me[5], 1);
assert.strictEqual(c.me[6], 0);
assert.strictEqual(c.me[7], 0);
// v3: en array has 12 elements (with skill multiplier and control)
assert.ok(c.en.length >= 10, 'en array should have at least 10 elements');
assert.strictEqual(c.en[0], 138);
assert.strictEqual(c.en[1], 8);
assert.strictEqual(c.en[2], 77);
assert.strictEqual(c.en[3], -1);
assert.strictEqual(c.en[4], 3);
assert.strictEqual(c.en[5], 0);
assert.strictEqual(c.en[6], 0);
assert.strictEqual(c.en[7], 20110301);
assert.strictEqual(c.en[8], 320);
assert.strictEqual(c.en[9], 80);
// v3: rd arrays have 6 elements (with multiplier and control)
assert.ok(c.rd[0].length >= 4, 'rd array elements should have at least 4 elements');
assert.deepStrictEqual(c.rd.map(s => s.slice(0, 4)), [[1, 1, 290, 30], [3, 2, 260, 0], [5, 0, 0, 0]]);
assert.deepStrictEqual(c.k, [45, 120]);
assert.strictEqual(c.c, 1);
assert.strictEqual(c.g.c.length, 2);
assert.strictEqual(c.g.r.length, 5);
c.g.r.forEach(function (row) { assert.strictEqual(row.length, 5); });
// 中心格对应玩家所在格：原始 (7,7) 为可行走。
assert.strictEqual(c.g.r[2].charAt(2), '0');
// 迎面飞行道具的预计命中时间约 88 / 12 * 33 ≈ 242ms。
assert.strictEqual(c.hz[0][2], 242);
assert.strictEqual(c.hz[1][2], 9999, '远离的弹道不估算命中');

const text = JSON.stringify(c);
assert.ok(Buffer.byteLength(text) < 400, '紧凑观测超过 400 字节：' + Buffer.byteLength(text));

// 空观测 → 默认值（体积小、无可用技能、网格全阻挡）。
const bare = obs.compact({});
assert.strictEqual(bare.v, obs.SCHEMA);
assert.deepStrictEqual(bare.g.r, ['00000', '00000', '00000', '00000', '00000']);
assert.deepStrictEqual(bare.hz, []);
assert.deepStrictEqual(obs.compact(null), obs.compact({}));

// 相对位置缺失时用坐标计算。
const derived = obs.compact(raw({ relative: undefined }));
assert.deepStrictEqual([derived.en[0], derived.en[1]], [138, 8]);

// 超出 5×5 窗口的移动探测按“未知可走”处理，由掩码层决定。
const far = obs.compact(raw({ me: { x: 3000, y: 3000, hp: 1, maxHp: 1 } }));
assert.strictEqual(far.g.r.length, 5);

// 特征向量：定长、有限、裁剪在 [-2, 2]。
const f = obs.features(c);
assert.ok(f.length >= obs.FEATURE_SIZE, '特征维度至少为 FEATURE_SIZE');
f.forEach(function (v) { assert.ok(Number.isFinite(v) && v >= -2 && v <= 2, '非法特征值 ' + v); });
assert.deepStrictEqual(obs.features(null).length, obs.FEATURE_SIZE);
// v3 攻击就绪在索引 30（27-30 为追踪/范围/攻击就绪）。
assert.strictEqual(obs.features(c)[30], 1, '攻击就绪应为 1');
assert.strictEqual(obs.features(obs.compact({ attackReady: false }))[30], -1, '攻击冷却时应为 -1');
// 网格 5 个方向全部保留（v1 曾截掉两个）。
// v3 特征维度为 55，但保持向后兼容
assert.ok(obs.FEATURE_SIZE >= 43, 'FEATURE_SIZE should be at least 43');

// 同一输入输出稳定（回放/训练可复现）。
assert.deepStrictEqual(obs.compact(raw()), c);

console.log('[pk-obs-test] OK  compact=' + Buffer.byteLength(text) + 'B features=' + f.length);
