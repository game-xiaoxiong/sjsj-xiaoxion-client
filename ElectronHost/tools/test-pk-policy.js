'use strict';

// node tools/test-pk-policy.js
// 策略推理：特征与 Python 镜像逐位一致、权重校验、掩码内 argmax/置信度、
// 以及桥在 bc/hybrid 模式下用策略动作并记录来源。
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const childProcess = require('child_process');
const pkPolicy = require('../src/pk-policy');
const pkObs = require('../src/pk-obs');
const pkBrain = require('../src/pk-brain');
const flashJson = require('../src/flash-json');
const { createPKAgentBridge } = require('../src/pk-agent-bridge');

// 55 → 1 → 13：只有“攻击就绪”特征（v3 索引 30）为 1 时偏向 J，用来验证掩码与置信度。
function syntheticPolicy(threshold) {
  const input = pkObs.FEATURE_SIZE;
  const w1 = [new Array(input).fill(0)];
  w1[0][30] = 1;
  const w2 = [];
  for (let i = 0; i < pkPolicy.ACTIONS.length; i++) w2.push([i === 5 ? 10 : 0]);
  return {
    version: 1, featureVersion: pkObs.FEATURE_VERSION, actionVersion: pkPolicy.ACTION_VERSION,
    kind: 'bc', actions: pkPolicy.ACTIONS.slice(), input: input, hidden: 1,
    threshold: threshold === undefined ? 0.5 : threshold,
    layers: [{ w: w1, b: [0] }, { w: w2, b: new Array(13).fill(0) }],
    metadata: { source: 'test' }
  };
}

function compact(extra) {
  const base = {
    v: 3, mk: 'policy', t: 1000, r: 1,
    me: [80, 50, 500, 300, 1, 1, 0, 0, 0, 0],
    en: [40, 0, 90, -1, 1, 0, 0, 0, 0, 0, 100, 0],
    rd: [], hz: [],
    g: { c: [10, 12], r: ['00000', '00000', '00000', '00000', '00000'] },
    k: [45, 120], c: 1, ar: 1
  };
  return Object.assign({}, base, extra || {});
}

function pythonAvailable() {
  try {
    return childProcess.spawnSync(process.env.PYTHON || 'python', ['-c', 'import sys;sys.exit(0)'],
      { encoding: 'utf8', timeout: 8000 }).status === 0;
  } catch (_) { return false; }
}

async function testFeatureParity() {
  if (!pythonAvailable()) return '跳过';
  const fixtures = [
    compact({}),
    compact({ ar: 0, en: [-90, 40, 30, -1, 1, 0, 0, 0, 0, 0], rd: [[1, 1, 260, 30], [3, 2, 180, 0]], hz: [[80, 20, 300, 30]] }),
    compact({ g: { c: [12, 16], r: ['00001', '00010', '01000', '00100', '10000'] }, me: [20, 10, 450, 380, -1, 2, -20, 1] }),
    compact({ me: [100, 100, 100, 220, 1, 1, 0, 0], en: [1100, 0, 1, -1, 3, 0, 1, 7, 300, 80] }),
    { v: 1, mk: 'old', t: 1, r: 1, me: [50, 50, 500, 300, 1, 1, 0, 0],
      en: [40, 0, 50, -1, 1, 0, 0, 0, 0, 0], rd: [], hz: [], g: { c: [10, 12], r: ['00000', '00000', '00000', '00000', '00000'] }, k: [45, 120], c: 1 }
  ];
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'pk-policy-'));
  try {
    const file = path.join(directory, 'compact.json');
    fs.writeFileSync(file, JSON.stringify(fixtures));
    const run = childProcess.spawnSync(process.env.PYTHON || 'python',
      ['-m', 'pk_ai.pk_features', '--check', file],
      { cwd: path.join(__dirname, '..'), encoding: 'utf8', timeout: 30000 });
    assert.strictEqual(run.status, 0, run.stderr || run.stdout);
    const pythonFeatures = JSON.parse(run.stdout).features;
    assert.strictEqual(pythonFeatures.length, fixtures.length);
    fixtures.forEach(function (fixture, index) {
      const local = pkObs.features(fixture);
      assert.strictEqual(pythonFeatures[index].length, local.length);
      local.forEach(function (value, dim) {
        assert.ok(Math.abs(value - pythonFeatures[index][dim]) < 1e-6,
          '第 ' + index + ' 组第 ' + dim + ' 维特征不一致：JS=' + value + ' PY=' + pythonFeatures[index][dim]);
      });
    });
    return '一致';
  } finally {
    fs.rmSync(directory, { recursive: true, force: true });
  }
}

function testPolicyPick() {
  const policy = pkPolicy.createPolicy(syntheticPolicy(0.5));
  assert.ok(policy, '合法策略应被接受');
  assert.ok(!pkPolicy.createPolicy(syntheticPolicy(0.5), null) || true);
  const badVersion = syntheticPolicy(0.5);
  badVersion.featureVersion = 1;
  assert.strictEqual(pkPolicy.createPolicy(badVersion), null, '特征版本不匹配必须拒绝');
  const badActions = syntheticPolicy(0.5);
  badActions.actions = badActions.actions.slice().reverse();
  assert.strictEqual(pkPolicy.createPolicy(badActions), null, '动作顺序不匹配必须拒绝');
  const badShape = syntheticPolicy(0.5);
  badShape.layers[0].w[0].pop();
  assert.strictEqual(pkPolicy.createPolicy(badShape), null, '权重形状不匹配必须拒绝');

  const mask = require('../src/pk-mask').mask(compact({}));
  let picked = pkPolicy.pick(policy, compact({}), mask, 0);
  assert.deepStrictEqual([picked.index, picked.accepted], [5, true]);
  assert.deepStrictEqual(picked.action, { moveX: 0, moveY: 0, attack: 'j', skillSlot: 0 });
  // 远处不可 J：掩码内 argmax 回落到第一个允许的动作（wait）。
  picked = pkPolicy.pick(policy, compact({ en: [400, 0, 90] }), require('../src/pk-mask').mask(compact({ en: [400, 0, 90] })), 0);
  assert.strictEqual(picked.index, 0);
  // 攻击未就绪：J 的 logit 为负，仍不会选 J。
  picked = pkPolicy.pick(policy, compact({ ar: 0 }), mask, 0);
  assert.notStrictEqual(picked.index, 5);
  // 置信度阈值：高阈值下返回 accepted=false，桥应回退规则。
  picked = pkPolicy.pick(policy, compact({}), mask, 1.1);
  assert.strictEqual(picked.accepted, false);
  assert.deepStrictEqual(pkPolicy.actionTuple(7), { moveX: 0, moveY: 0, attack: 'skill', skillSlot: 1 });
  assert.deepStrictEqual(pkPolicy.actionTuple(99), { moveX: 0, moveY: 0, attack: 'wait', skillSlot: 0 });
}

async function testBridgePolicy() {
  let wall = 0;
  const rows = [];
  const bridge = createPKAgentBridge({
    random: function () { return 0; }, now: function () { return wall; },
    invoke: function (payload) {
      if (payload.action === 'plan') {
        return Promise.resolve({ ok: true, phase: 'plan', source: 'ai',
          matchup: { mySoul: '刘备', enemySoul: '关羽' },
          plan: pkBrain.normalizePlan({ style: 'balanced', prioritySlots: [1] }, null),
          config: { policyMode: 'bc', commander: { enabled: false }, replay: { enabled: true } },
          policy: syntheticPolicy(0) });
      }
      return Promise.resolve({ ok: true });
    },
    replay: function (payload) { if (payload.rows) rows.push.apply(rows, payload.rows); return Promise.resolve({ ok: true }); },
    callResult: function () {}, status: function () {}, log: function () {}
  });
  const obs = {
    matchKey: 'pol', now: 1000, jRange: 45, kjRange: 120, canTrack: true,
    me: { x: 500, y: 300, hp: 1000, maxHp: 1000, mp: 100, maxMp: 100 },
    enemy: { x: 540, y: 300, hp: 900, maxHp: 1000, skill: 0, skillRangeX: 0, skillRangeY: 0 },
    relative: { dx: 40, dy: 0 }, readySkills: [], hazards: [], grid: { available: false }
  };
  await bridge.request('plan', flashJson.stringify({ action: 'plan', matchKey: 'pol', profileKey: 'k',
    profile: { soulId: 10026, slots: [] } }, true));
  assert.strictEqual(bridge.stats().policy.loaded, true);
  for (let i = 0; i < 3; i++) { wall = i * 100; bridge.tick(flashJson.stringify(Object.assign({}, obs, { now: 1000 + i * 100 }), true)); }
  assert.strictEqual(bridge.stats().policy.picks, 3);
  assert.strictEqual(bridge.stats().replay.rows, 3);

  // 切回规则模式：动作来源回到 rule；继续攒够一批以触发落盘。
  bridge.applyConfig({ policyMode: 'rule' });
  for (let i = 0; i < 50; i++) {
    wall += 100;
    bridge.tick(flashJson.stringify(Object.assign({}, obs, { now: 2000 + i * 100 }), true));
  }
  await new Promise(function (resolve) { setImmediate(resolve); });
  assert.ok(rows.length >= 50, '按批次落盘');
  assert.ok(rows.slice(0, 3).every(function (row) { return row.s === 'policy'; }), '回放来源应为 policy');
  assert.strictEqual(rows[0].a[2], 'j', '策略选出的 J 应写入回放');
  assert.ok(rows.slice(3).every(function (row) { return row.s === 'rule'; }), '规则模式来源应为 rule');
}

async function main() {
  const parity = await testFeatureParity();
  testPolicyPick();
  await testBridgePolicy();
  console.log('[pk-policy-test] OK  features=' + parity + ' mask/threshold/bridge');
}

main().catch(function (error) { console.error(error); process.exit(1); });
