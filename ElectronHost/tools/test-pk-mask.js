'use strict';

// node tools/test-pk-mask.js
// 动作掩码：规则、边界、规则大脑产出的动作必须始终落在掩码内，以及与 Python 镜像逐位一致。
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const childProcess = require('child_process');
const pkMask = require('../src/pk-mask');
const pkObs = require('../src/pk-obs');
const pkBrain = require('../src/pk-brain');

function rows(pattern) {
  return pattern.split('|');
}

function compact(extra) {
  const base = {
    v: 1, mk: 'm', t: 1000, r: 1,
    me: [80, 50, 500, 300, 1, 1, 0, 0],
    en: [40, 0, 90, -1, 1, 0, 0, 0, 0, 0],
    rd: [], hz: [],
    g: { c: [10, 12], r: ['00000', '00000', '00000', '00000', '00000'] },
    k: [45, 120], c: 1
  };
  return Object.assign({}, base, extra || {});
}

// 基础判定。
let m = pkMask.mask(compact({ rd: [[1, 1, 290, 30], [2, 2, 260, 0], [3, 0, 0, 0], [4, 0, 100, 30]] }));
assert.deepStrictEqual(m.mv, { up: true, down: true, left: true, right: true });
assert.strictEqual(m.j, true);
assert.strictEqual(m.kj, true);
assert.deepStrictEqual(m.sk, { 1: true, 2: true, 3: true, 4: true, 5: false, 6: false });
// 未声明命中方式的技能按默认近身范围（100×30）判定。
assert.strictEqual(pkMask.mask(compact({ en: [200, 0, 90], rd: [[4, 0, 0, 0]] })).sk[4], false);

// 距离与 Y 轴。
m = pkMask.mask(compact({ en: [60, 0, 90] }));
assert.strictEqual(m.j, false, 'J 超距');
assert.strictEqual(m.kj, true);
m = pkMask.mask(compact({ en: [40, 30, 90] }));
assert.strictEqual(m.j, false, 'Y 未对齐');
assert.strictEqual(m.kj, false);
m = pkMask.mask(compact({ en: [130, 0, 90] }));
assert.strictEqual(m.kj, false);

// 技能：线性（方法 1）与圆形（方法 2）。
m = pkMask.mask(compact({ en: [200, 0, 90], rd: [[1, 1, 250, 30], [2, 2, 180, 0]] }));
assert.strictEqual(m.sk[1], true, '线性技能 ax < reach-12');
assert.strictEqual(m.sk[2], false, '圆形技能超出半径');
m = pkMask.mask(compact({ en: [100, 40, 90], rd: [[1, 1, 250, 30], [2, 2, 180, 0]] }));
assert.strictEqual(m.sk[1], false, '线性技能 Y 超出容差');
assert.strictEqual(m.sk[2], true, '圆形技能不看单轴');

// 墙体：中心 (500,300) → 格 (50,25)。上方 y-18=282 → 格 23，落在窗口顶行。
m = pkMask.mask(compact({
  g: { c: [10, 12], r: ['00100', '00000', '00000', '00000', '00000'] }
}));
assert.strictEqual(m.mv.up, false, '上方是墙');
assert.strictEqual(m.mv.down, true);

// allowed / rejectReason。
m = pkMask.mask(compact({ en: [40, 0], rd: [[1, 1, 290, 30]] }));
assert.strictEqual(pkMask.allowed(m, { moveX: 1, moveY: 0, attack: 'wait' }), true);
assert.strictEqual(pkMask.allowed(m, { moveX: 0, moveY: 0, attack: 'j' }), true);
assert.strictEqual(pkMask.allowed(m, { moveX: 0, moveY: 0, attack: 'skill', skillSlot: 1 }), true);
assert.strictEqual(pkMask.allowed(m, { moveX: 0, moveY: 0, attack: 'skill', skillSlot: 4 }), false);
assert.strictEqual(pkMask.rejectReason(m, { moveX: 0, moveY: 0, attack: 'skill', skillSlot: 4 }), 'skill-4-unavailable');
assert.deepStrictEqual(pkMask.neutral(), { moveX: 0, moveY: 0, attack: 'wait', skillSlot: 0 });
const walled = pkMask.mask(compact({ g: { c: [10, 12], r: ['00100', '00000', '00000', '00000', '00000'] } }));
assert.strictEqual(pkMask.rejectReason(walled, { moveX: 0, moveY: -1, attack: 'wait' }), 'wall-up');

// 规则大脑产出的动作必须始终被掩码允许（否则桥会把它降级，等于决策被吞掉）。
function rawObs(extra) {
  const base = {
    matchKey: 'mask', now: 1000, jRange: 45, kjRange: 120, canTrack: true,
    me: { x: 500, y: 300, hp: 1000, maxHp: 1000, mp: 100, maxMp: 100 },
    enemy: { x: 540, y: 300, hp: 1000, maxHp: 1000, skill: 0, skillName: '', skillRangeX: 0, skillRangeY: 0 },
    readySkills: [], hazards: [], grid: { available: false }
  };
  const out = Object.assign({}, base, extra || {});
  out.me = Object.assign({}, base.me, extra && extra.me);
  out.enemy = Object.assign({}, base.enemy, extra && extra.enemy);
  out.relative = { dx: out.enemy.x - out.me.x, dy: out.enemy.y - out.me.y };
  return out;
}
const skills = [
  { slot: 1, name: '致残', hitTestMethod: 1, x: 30, rangeX: 260, rangeY: 70, rangeR: 0 },
  { slot: 2, name: '义剑', hitTestMethod: 1, x: 30, rangeX: 290, rangeY: 70, rangeR: 0 },
  { slot: 3, name: '驭剑', hitTestMethod: 2, x: 0, rangeX: 0, rangeY: 0, rangeR: 260 }
];
const plan = pkBrain.normalizePlan({ style: 'balanced', prioritySlots: [1, 2, 3], normalHitsBeforeSkill: 2,
  threats: [{ name: '威震华夏', reaction: 'dodge' }] }, null);
const brain = pkBrain.createBrain({ random: function () { return 0; } });
brain.setPlan('mask', plan, 'test');
const scenarios = [
  rawObs({}),
  rawObs({ enemy: { x: 900, y: 300 } }),
  rawObs({ enemy: { x: 560, y: 360 } }),
  rawObs({ readySkills: skills, enemy: { x: 760 } }),
  rawObs({ readySkills: skills, enemy: { skill: 9, skillName: '威震华夏', skillRangeX: 300, skillRangeY: 80 } }),
  rawObs({ me: { hp: 200 }, readySkills: skills, enemy: { x: 700 } }),
  rawObs({ enemy: { x: 900 }, hazards: [{ x: 640, y: 300, vx: -12, rangeY: 30 }] }),
  rawObs({ grid: { available: true, originX: 47, originY: 22, cellWidth: 10, cellHeight: 12,
    rows: Array.from({ length: 15 }, function (_, y) { return (y === 0 ? '1' : '0').repeat(15); }) },
    enemy: { y: 300 } })
];
const compacts = [];
scenarios.forEach(function (obs, index) {
  obs.now = 1000 + index * 500;
  const act = brain.step(obs);
  const c = pkObs.compact(obs);
  compacts.push(c);
  const mask = pkMask.mask(c);
  assert.ok(pkMask.allowed(mask, act), '场景 ' + index + ' 动作越权：'
    + JSON.stringify(act) + ' → ' + pkMask.rejectReason(mask, act) + ' obs=' + JSON.stringify(c));
});

// Python 镜像一致性（没有 Python 或脚本时跳过，但报告出来）。
// 规范副本随仓库走（tools/pk_mask.py）；也兼容放在 maiyatang-ai 目录的旧位置。
const aiHome = process.env.MAIYATANG_AI_HOME || path.join(__dirname, '..', '..', '..', 'maiyatang-ai');
const pythonScript = [path.join(__dirname, '..', 'pk_ai', 'pk_mask.py'),
  path.join(__dirname, 'pk_mask.py'), path.join(aiHome, 'pk_mask.py')]
  .find(function (candidate) { return fs.existsSync(candidate); });
function pythonAvailable() {
  try {
    const probe = childProcess.spawnSync(process.env.PYTHON || 'python', ['-c', 'import sys;sys.exit(0)'],
      { encoding: 'utf8', timeout: 8000 });
    return probe.status === 0;
  } catch (_) { return false; }
}
let pythonChecked = false;
if (pythonScript && pythonAvailable()) {
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'pk-mask-')), 'compact.json');
  fs.writeFileSync(file, JSON.stringify(compacts));
  const run = childProcess.spawnSync(process.env.PYTHON || 'python', [pythonScript, '--check', file],
    { encoding: 'utf8', timeout: 20000 });
  assert.strictEqual(run.status, 0, 'Python 掩码脚本失败：' + (run.stderr || run.stdout));
  const py = JSON.parse(run.stdout);
  assert.strictEqual(py.masks.length, compacts.length);
  py.masks.forEach(function (mask, index) {
    assert.deepStrictEqual(mask, JSON.parse(JSON.stringify(pkMask.mask(compacts[index]))),
      '第 ' + index + ' 个观测的 JS/Python 掩码不一致');
  });
  fs.rmSync(path.dirname(file), { recursive: true, force: true });
  pythonChecked = true;
}

console.log('[pk-mask-test] OK  scenarios=' + scenarios.length
  + ' python=' + (pythonChecked ? '一致' : '跳过'));
