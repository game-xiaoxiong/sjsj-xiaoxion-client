'use strict';

// node tools/test-pk-brain.js
// 离线回归：战术大脑决策、preload 桥（同步 tick / 方案替换 / 中场调整 / 结算统计）、
// 主进程对位分析（知识库查询、模型方案、缓存、连败重算、模型不可用时的启发式方案）。
// 使用临时向量库和本地假模型服务，不调用真实模型、不连接游戏。
const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const http = require('http');
const pkBrain = require('../src/pk-brain');
const flashJson = require('../src/flash-json');
const { createPKAgentBridge } = require('../src/pk-agent-bridge');
const { createLocalKnowledgeStore } = require('../src/local-knowledge');
const { dispatchKnowledge } = require('../src/game-session-bridge');

const GAME_DATA = path.join(__dirname, '..', 'data', 'game-data.json');

function sk(slot, name, extra) {
  return Object.assign({ slot: slot, id: 1000 + slot, name: name, x: 0, y: 0,
    rangeX: 200, rangeY: 60, rangeR: 0, hitTestMethod: 1, coolTime: 4000, consumeMP: 10, type: 1 }, extra || {});
}

const PROFILE = {
  soulId: 10026, level: 60,
  slots: [
    { slot: 1, skills: [sk(1, '致残', { rangeX: 250 })] },
    { slot: 2, skills: [sk(2, '义剑', { rangeX: 290 })] },
    { slot: 3, skills: [sk(3, '驭剑', { hitTestMethod: 2, rangeR: 260, coolTime: 3000 })] },
    { slot: 4, skills: [] }, { slot: 5, skills: [] }, { slot: 6, skills: [] }
  ],
  enemy: { soulId: 10011, level: 60 }
};

function obs(extra) {
  const base = {
    matchKey: 'm1', now: 1000, jRange: 45, kjRange: 120, canTrack: true,
    me: { x: 500, y: 300, hp: 1000, maxHp: 1000 },
    enemy: { x: 540, y: 300, hp: 1000, maxHp: 1000, skill: 0, skillName: '', skillRangeX: 0, skillRangeY: 0 },
    readySkills: [], hazards: [], grid: { available: false }
  };
  const out = Object.assign({}, base, extra || {});
  out.me = Object.assign({}, base.me, extra && extra.me);
  out.enemy = Object.assign({}, base.enemy, extra && extra.enemy);
  out.relative = { dx: out.enemy.x - out.me.x, dy: out.enemy.y - out.me.y };
  return out;
}

function testPlanNormalization() {
  const plan = pkBrain.normalizePlan({
    style: 'berserk', opener: [9, 1, 4, 2], prioritySlots: [3, 3, 0, 2], kjRange: 999,
    combos: [{ slots: [1, 7, 2], when: 'punish' }, { slots: [5] }],
    threats: [{ name: '威震华夏', reaction: 'teleport' }, { name: '' }], reactionMs: 5
  }, PROFILE);
  assert.strictEqual(plan.style, 'balanced');
  assert.deepStrictEqual(plan.opener, [1, 2], '不存在/未配置的槽位被剔除');
  assert.deepStrictEqual(plan.prioritySlots, [3, 2]);
  assert.deepStrictEqual(plan.combos, [{ name: '', slots: [1, 2], when: 'punish' }]);
  assert.deepStrictEqual(plan.threats, [{ name: '威震华夏', reaction: 'dodge' }]);
  assert.strictEqual(plan.kjRange, 220);
  assert.strictEqual(plan.reactionMs, 120);
}

function testHeuristicUsesKnowledge(store) {
  const liuBei = store.getSoul('10026');
  const guanYu = store.getSoul('10011');
  assert.ok(liuBei && guanYu, '武魂知识库已导入');
  const plan = pkBrain.heuristicPlan(PROFILE, liuBei, guanYu);
  const names = plan.threats.map(function (t) { return t.name; });
  assert.ok(names.indexOf('威震华夏') >= 0, '敌方击飞技能被列为威胁：' + names.join(','));
  assert.ok(plan.threats.every(function (t) { return guanYu.text.indexOf(t.name) >= 0; }), '威胁只来自敌方真实技能');
  assert.ok(plan.opener.length >= 1);
  assert.ok(plan.opener.indexOf(1) >= 0, '致残（减速）被识别为控制起手');
}

function testBrainDecisions() {
  const ready = [sk(1, '致残', { rangeX: 250 }), sk(2, '义剑', { rangeX: 290 })];
  const plan = pkBrain.normalizePlan({
    style: 'balanced', opener: [], prioritySlots: [2, 1], normalHitsBeforeSkill: 2, reactionMs: 200,
    escapeSlots: [], threats: [{ name: '威震华夏', reaction: 'dodge' }], burstEnemyHpBelow: 0.2
  }, PROFILE);
  let brain = pkBrain.createBrain({ random: function () { return 0; } });
  brain.setPlan('m1', plan, 'test');

  // 不同 Y 轴：先对齐。
  let a = brain.step(obs({ enemy: { x: 700, y: 360 } }));
  assert.deepStrictEqual([a.moveX, a.moveY, a.attack], [0, 1, 'wait']);
  // 同一 Y、远：接近。
  a = brain.step(obs({ now: 1100, enemy: { x: 900 } }));
  assert.deepStrictEqual([a.moveX, a.attack], [1, 'wait']);
  // 贴身：先 J 两下，再插技能。
  a = brain.step(obs({ now: 1200, readySkills: ready }));
  assert.strictEqual(a.attack, 'j');
  a = brain.step(obs({ now: 1300, readySkills: ready }));
  assert.strictEqual(a.attack, 'j');
  a = brain.step(obs({ now: 1400, readySkills: ready }));
  assert.deepStrictEqual([a.attack, a.skillSlot], ['skill', 2], '普攻后按优先级放技能');

  // 敌方起手威胁技能：反应时间内不动，过了反应时间侧移躲开。
  a = brain.step(obs({ now: 2000, enemy: { skill: 555, skillName: '威震华夏', skillRangeX: 200, skillRangeY: 80 } }));
  assert.notStrictEqual(a.intent, 'dodge', '人类反应延迟：刚起手还没反应过来');
  a = brain.step(obs({ now: 2250, enemy: { skill: 555, skillName: '威震华夏', skillRangeX: 200, skillRangeY: 80 } }));
  assert.strictEqual(a.intent, 'dodge');
  assert.strictEqual(a.moveX, 0);
  assert.ok(a.moveY === 1 || a.moveY === -1);
  // 躲闪动作持续一小段，避免左右横跳。
  const again = brain.step(obs({ now: 2350, enemy: { skill: 555, skillName: '威震华夏', skillRangeX: 200, skillRangeY: 80 } }));
  assert.deepStrictEqual([again.intent, again.moveY], ['dodge', a.moveY]);
  // 收招后的硬直窗口：立刻用技能惩罚。
  a = brain.step(obs({ now: 2800, readySkills: ready, enemy: { skill: 0 } }));
  assert.deepStrictEqual([a.intent, a.attack], ['punish', 'skill']);

  // 墙挡住一侧时向另一侧躲。
  brain = pkBrain.createBrain({ random: function () { return 0; } });
  brain.setPlan('m2', plan, 'test');
  const grid = { available: true, originX: 43, originY: 23, cellWidth: 10, cellHeight: 12,
    rows: Array.from({ length: 15 }, function (_, y) { return (y === 0 ? '1' : '0').repeat(15); }) };
  // 我在 (500,300) → 格子 (50,25)，上方 y-18=282 → 行 23-23=0 为墙。
  brain.step(obs({ matchKey: 'm2', now: 100, grid: grid, enemy: { y: 300, skill: 9, skillName: '威震华夏', skillRangeX: 200, skillRangeY: 80 } }));
  a = brain.step(obs({ matchKey: 'm2', now: 400, grid: grid, enemy: { y: 300, skill: 9, skillName: '威震华夏', skillRangeX: 200, skillRangeY: 80 } }));
  assert.deepStrictEqual([a.intent, a.moveY], ['dodge', 1], '上方是墙时往下躲');

  // 残血且血量劣势：转为风筝，用远程技能消耗而不是贴脸。
  brain = pkBrain.createBrain({ random: function () { return 0; } });
  brain.setPlan('m3', pkBrain.normalizePlan(Object.assign({}, plan, { pokeSlots: [2], retreatHpBelow: 0.3 }), PROFILE), 'test');
  a = brain.step(obs({ matchKey: 'm3', now: 100, me: { hp: 200 }, enemy: { x: 760 }, readySkills: ready }));
  assert.deepStrictEqual([a.intent, a.skillSlot], ['poke', 2]);
  a = brain.step(obs({ matchKey: 'm3', now: 200, me: { hp: 200 }, enemy: { x: 560 }, readySkills: [] }));
  assert.strictEqual(a.moveX, -1, '没有技能时拉开距离');

  // 飞行道具迎面而来：侧移。
  brain = pkBrain.createBrain({ random: function () { return 0; } });
  brain.setPlan('m4', plan, 'test');
  a = brain.step(obs({ matchKey: 'm4', enemy: { x: 900 }, hazards: [{ x: 640, y: 300, vx: -12, rangeY: 30 }] }));
  assert.strictEqual(a.intent, 'dodge');

  // 起手方案：首次够得着就按方案出，接着连招下一招。
  brain = pkBrain.createBrain({ random: function () { return 0; } });
  brain.setPlan('m5', pkBrain.normalizePlan(Object.assign({}, plan, { opener: [1, 2] }), PROFILE), 'test');
  a = brain.step(obs({ matchKey: 'm5', enemy: { x: 700 }, readySkills: ready }));
  assert.deepStrictEqual([a.intent, a.skillSlot], ['opener', 1]);
  a = brain.step(obs({ matchKey: 'm5', now: 1300, enemy: { x: 700 }, readySkills: [ready[1]] }));
  assert.deepStrictEqual([a.intent, a.skillSlot], ['combo', 2]);

  // 统计：伤害/承伤按来源记录，供结算经验与中场调整使用。
  brain = pkBrain.createBrain({ random: function () { return 0; } });
  brain.setPlan('m6', plan, 'test');
  brain.step(obs({ matchKey: 'm6', now: 0 }));
  brain.step(obs({ matchKey: 'm6', now: 500, enemy: { skill: 7, skillName: '千里单骑', skillRangeX: 300, skillRangeY: 60 } }));
  brain.step(obs({ matchKey: 'm6', now: 600, me: { hp: 600 }, enemy: { skill: 7, skillName: '千里单骑' } }));
  const summary = brain.summary('m6');
  assert.strictEqual(summary.taken, 400);
  assert.deepStrictEqual(summary.takenBy[0], { name: '千里单骑', amount: 400 });
  assert.strictEqual(brain.adjustDue('m6'), null, '不到 15 秒不调整');
  brain.step(obs({ matchKey: 'm6', now: 16000, me: { hp: 600 } }));
  const due = brain.adjustDue('m6');
  assert.ok(due && due.windowTaken === 400, '吃亏时请求中场调整');
}

async function testPreloadBridge() {
  const invoked = [];
  const results = [];
  let answerPlan = null;
  // 关闭实时指挥，单独验证 15 秒中场调整这条路径。
  const bridge = createPKAgentBridge({
    commander: false,
    random: function () { return 0; },
    invoke: function (payload) {
      invoked.push(payload);
      if (payload.action === 'plan') {
        return new Promise(function (resolve) { answerPlan = resolve; });
      }
      if (payload.action === 'adjust') {
        return Promise.resolve({ ok: true, phase: 'adjust', source: 'ai',
          plan: pkBrain.normalizePlan({ style: 'kite', prioritySlots: [1] }, PROFILE) });
      }
      return Promise.resolve({ ok: true, phase: 'finish', recordCount: 1 });
    },
    callResult: function (id, json) { results.push({ id: id, value: flashJson.parse(json), encoded: flashJson.isEncoded(json) }); },
    status: function () {},
    log: function () {}
  });
  const pending = bridge.request('mk-1', flashJson.stringify({
    action: 'plan', matchKey: 'mk', profileKey: 'pk-s10026-e10011', profile: PROFILE, enemySoulId: 10011
  }, true));
  // 模型还没回：tick 用本地启发式方案立即出动作，且返回 ASCII 封套。
  const reply = bridge.tick(flashJson.stringify(obs({ matchKey: 'mk' }), true));
  assert.ok(flashJson.isEncoded(reply));
  const first = flashJson.parse(reply);
  assert.strictEqual(first.ok, true);
  assert.ok(['j', 'kj', 'skill', 'wait'].indexOf(first.action.attack) >= 0);
  assert.strictEqual(bridge.brain.currentPlan().notes, '本地启发式方案（未使用模型）');
  await new Promise(function (resolve) { setImmediate(resolve); });
  answerPlan({ ok: true, phase: 'plan', source: 'ai', matchup: { mySoul: '刘备', enemySoul: '关羽' },
    plan: pkBrain.normalizePlan({ style: 'counter', prioritySlots: [2] }, PROFILE) });
  await pending;
  assert.strictEqual(bridge.brain.currentPlan().style, 'counter', '模型方案到达后替换');
  assert.strictEqual(results[0].id, 'mk-1');
  assert.strictEqual(results[0].encoded, true);

  // 吃亏 15 秒以上 → 自动发 adjust，方案被替换，且不回写 SWF。
  bridge.tick(flashJson.stringify(obs({ matchKey: 'mk', now: 2000 }), true));
  bridge.tick(flashJson.stringify(obs({ matchKey: 'mk', now: 2100, me: { hp: 500 } }), true));
  bridge.tick(flashJson.stringify(obs({ matchKey: 'mk', now: 20000, me: { hp: 500 } }), true));
  await new Promise(function (resolve) { setImmediate(resolve); });
  await new Promise(function (resolve) { setImmediate(resolve); });
  const adjust = invoked.filter(function (p) { return p.action === 'adjust'; })[0];
  assert.ok(adjust, 'adjust 已请求');
  assert.strictEqual(adjust.profileKey, 'pk-s10026-e10011');
  assert.ok(adjust.summary.windowTaken >= 500);
  assert.strictEqual(bridge.brain.currentPlan().style, 'kite');
  assert.strictEqual(results.length, 1, 'adjust 结果不回写 SWF');

  // 结算：附上本场统计。
  await bridge.request('mk-finish', flashJson.stringify({ action: 'finish', matchKey: 'mk', profileKey: 'pk-s10026-e10011',
    outcome: 'loss', summary: 'round=1' }, true));
  const finish = invoked.filter(function (p) { return p.action === 'finish'; })[0];
  assert.strictEqual(finish.stats.enemySoul, '10011');
  assert.strictEqual(finish.stats.taken, 500);
  assert.ok(/taken=500/.test(finish.summary));

  // 非法快照不抛异常。
  assert.strictEqual(flashJson.parse(bridge.tick('{bad')).ok, false);
}

function testIntent() {
  assert.strictEqual(pkBrain.normalizeIntent({ mode: 'fly' }), null);
  const it = pkBrain.normalizeIntent({ mode: 'kite', range: 9999, next: [2, 2, 9, 1], avoid: ['威震华夏', ''],
    ttl: 99999, why: '对方突进霸体，先拉开距离再消耗他' });
  assert.deepStrictEqual(it, { mode: 'kite', range: 400, next: [2, 1], avoid: ['威震华夏'], ttl: 4000,
    why: '对方突进霸体，先拉开距离再消耗他' });

  const ready = [sk(1, '致残', { rangeX: 250 }), sk(2, '义剑', { rangeX: 290 })];
  const plan = pkBrain.normalizePlan({ style: 'aggressive', prioritySlots: [1, 2], normalHitsBeforeSkill: 2 }, PROFILE);
  const brain = pkBrain.createBrain({ random: function () { return 0; } });
  brain.setPlan('i1', plan, 'test');
  // 方案是压制：贴身 J。
  let a = brain.step(obs({ matchKey: 'i1', now: 1000, readySkills: ready }));
  assert.strictEqual(a.attack, 'j');
  // 指挥要求风筝到 250：贴身时后撤，原因带上意图标签。
  brain.setIntent('i1', { mode: 'kite', range: 250, next: [2], ttl: 1000 });
  a = brain.step(obs({ matchKey: 'i1', now: 1100, readySkills: [] }));
  assert.deepStrictEqual([a.moveX, a.intent], [-1, 'kite']);
  assert.ok(a.reason.indexOf('[风筝]') === 0);
  // 优先槽位按指挥：够得着时先用 2。
  a = brain.step(obs({ matchKey: 'i1', now: 1200, enemy: { x: 760 }, readySkills: ready }));
  assert.deepStrictEqual([a.attack, a.skillSlot], ['skill', 2]);
  // 过期后回到方案本身。
  a = brain.step(obs({ matchKey: 'i1', now: 2200, readySkills: [] }));
  assert.strictEqual(a.attack, 'j');
  assert.strictEqual(brain.currentIntent(), null);
  // 指挥追加的躲避技能也会触发闪避。
  brain.setIntent('i1', { mode: 'press', avoid: ['刮骨疗毒'], ttl: 3000 });
  brain.step(obs({ matchKey: 'i1', now: 2300, enemy: { skill: 77, skillName: '刮骨疗毒', skillRangeX: 120, skillRangeY: 60 } }));
  a = brain.step(obs({ matchKey: 'i1', now: 2600, enemy: { skill: 77, skillName: '刮骨疗毒', skillRangeX: 120, skillRangeY: 60 } }));
  assert.strictEqual(a.intent, 'dodge');
  // 紧凑战况：包含血量、敌方正在放的技能、近况事件，长度在 ~150 token 以内。
  // 与 bridge.tick 一致：先 step（记录掉血事件），再 describe 同一份快照。
  const last = obs({ matchKey: 'i1', now: 2700, me: { hp: 640, mp: 50, maxMp: 100 },
    enemy: { skill: 77, skillName: '刮骨疗毒', skillRangeX: 120 }, readySkills: ready });
  brain.step(last);
  const text = brain.describe(last);
  assert.ok(/我 血64% 蓝50%/.test(text), text);
  assert.ok(text.indexOf('正放:刮骨疗毒(范围120)') >= 0, text);
  assert.ok(text.indexOf('敌起手刮骨疗毒') >= 0, text);
  assert.ok(text.indexOf('我被刮骨疗毒打掉36%') >= 0, text);
  assert.ok(text.indexOf('1致残(250) 2义剑(290)') >= 0, text);
  assert.ok(text.indexOf('当前意图:压上') >= 0, text);
  assert.ok(text.length < 300, 'describe 过长：' + text.length);
}

async function testCommander() {
  let wall = 0;
  const invoked = [];
  const pendingCommands = [];
  const statuses = [];
  const bridge = createPKAgentBridge({
    random: function () { return 0; },
    now: function () { return wall; },
    invoke: function (payload) {
      invoked.push(payload);
      if (payload.action === 'plan') {
        return Promise.resolve({ ok: true, phase: 'plan', source: 'ai', matchup: { mySoul: '刘备', enemySoul: '关羽' },
          plan: pkBrain.normalizePlan({ style: 'aggressive', prioritySlots: [1, 2] }, PROFILE) });
      }
      if (payload.action === 'command') return new Promise(function (resolve) { pendingCommands.push(resolve); });
      return Promise.resolve({ ok: true });
    },
    callResult: function () {}, status: function (v) { statuses.push(v); }, log: function () {}
  });
  const tick = function (extra) { return flashJson.parse(bridge.tick(flashJson.stringify(obs(extra), true))); };
  const commands = function () { return invoked.filter(function (p) { return p.action === 'command'; }); };
  const flush = async function () { for (let i = 0; i < 3; i++) await new Promise(function (r) { setImmediate(r); }); };

  // 方案没回来之前不发指挥。
  tick({ matchKey: 'c1', now: 100 });
  assert.strictEqual(commands().length, 0);
  await bridge.request('c1-plan', flashJson.stringify({ action: 'plan', matchKey: 'c1', profileKey: 'k', profile: PROFILE }, true));
  // 每秒 2 次：500ms 一次，同时最多 1 个在途。
  tick({ matchKey: 'c1', now: 200 });
  assert.strictEqual(commands().length, 1);
  const first = commands()[0];
  assert.ok(first.stateText.indexOf('我 血100%') >= 0);
  assert.strictEqual(first.matchup, '刘备 vs 关羽');
  assert.ok(first.slotsText.indexOf('1致残') >= 0);
  wall = 600; tick({ matchKey: 'c1', now: 300 });
  assert.strictEqual(commands().length, 1, '上一个还在途，不重复发');
  // 回包到达（游戏时间只过了 500ms）：意图生效。
  tick({ matchKey: 'c1', now: 700 });
  pendingCommands.shift()({ ok: true, phase: 'command', intent: { mode: 'kite', range: 250, next: [], avoid: [], ttl: 2000, why: '拉开' },
    elapsedMs: 480, usage: { prompt_tokens: 520, completion_tokens: 30, prompt_cache_hit_tokens: 384 } });
  await flush();
  assert.strictEqual(bridge.brain.currentIntent().mode, 'kite');
  // 有效期从发出那一帧（now=200）算：2000ms → 到 2200 为止。
  wall = 650; tick({ matchKey: 'c1', now: 2100 }); // 这一拍同时发出第 2 次指挥（距上次 >500ms）
  assert.strictEqual(bridge.brain.currentIntent().mode, 'kite');
  assert.strictEqual(commands().length, 2);
  wall = 700; tick({ matchKey: 'c1', now: 2250 });
  assert.strictEqual(bridge.brain.currentIntent(), null, '按观测时刻计算有效期');
  assert.ok(statuses.some(function (v) { return v.action === 'command' && v.style === 'kite'; }));
  wall = 1000; tick({ matchKey: 'c1', now: 2300 });
  assert.strictEqual(commands().length, 2, '在途时不重复发');
  // 回包对应的战况已过去 3 秒以上：丢弃。
  tick({ matchKey: 'c1', now: 5200 });
  pendingCommands.shift()({ ok: true, intent: { mode: 'burst', ttl: 2000 }, elapsedMs: 1700, usage: {} });
  await flush();
  assert.notStrictEqual(bridge.brain.currentIntent() && bridge.brain.currentIntent().mode, 'burst');
  // 连续失败 3 次：退避 3 秒。第二次回包延迟 1.7 秒把 EMA 推到 800ms 以上，
  // 自适应已从 2Hz 降到 1Hz，所以这里的墙钟步长按 1100ms 走。
  assert.strictEqual(bridge.commandStats().mode, '1Hz');
  for (let i = 0; i < 3; i++) {
    wall += 1100; tick({ matchKey: 'c1', now: 5300 + i * 100 });
    pendingCommands.shift()({ ok: false, error: 'HTTP 429' });
    await flush();
  }
  const before = commands().length;
  wall += 1100; tick({ matchKey: 'c1', now: 5700 });
  assert.strictEqual(commands().length, before, '退避期间不发');
  wall += 3000; tick({ matchKey: 'c1', now: 5800 });
  assert.strictEqual(commands().length, before + 1, '退避结束恢复');
  pendingCommands.shift()({ ok: false });
  await flush();
  const stats = bridge.commandStats();
  assert.deepStrictEqual([stats.applied, stats.stale, stats.failed], [1, 1, 4]);
  assert.deepStrictEqual([stats.promptTokens, stats.completionTokens, stats.cachedTokens], [520, 30, 384]);
  // 实时指挥运行时不再触发 15 秒中场调整。
  tick({ matchKey: 'c1', now: 30000, me: { hp: 100 } });
  assert.strictEqual(invoked.filter(function (p) { return p.action === 'adjust'; }).length, 0);
  // 结算统计里附带指挥用量。
  await bridge.request('c1-finish', flashJson.stringify({ action: 'finish', matchKey: 'c1', profileKey: 'k', outcome: 'win' }, true));
  const finish = invoked.filter(function (p) { return p.action === 'finish'; })[0];
  assert.strictEqual(finish.stats.commands.applied, 1);

  // 模型不可用（启发式方案）时不开实时指挥。
  const offline = createPKAgentBridge({ random: function () { return 0; }, now: function () { return 0; },
    invoke: function (payload) {
      invoked.push(payload);
      return Promise.resolve({ ok: true, phase: 'plan', source: 'heuristic', plan: pkBrain.normalizePlan({}, PROFILE) });
    }, callResult: function () {}, status: function () {}, log: function () {} });
  await offline.request('o-plan', flashJson.stringify({ action: 'plan', matchKey: 'o1', profileKey: 'k', profile: PROFILE }, true));
  const n = commands().length;
  offline.tick(flashJson.stringify(obs({ matchKey: 'o1', now: 100 }), true));
  assert.strictEqual(commands().length, n);
}

function fakeModel(answers) {
  const calls = [];
  const server = http.createServer(function (req, res) {
    const chunks = [];
    req.on('data', function (c) { chunks.push(c); });
    req.on('end', function () {
      const body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
      calls.push(body);
      const answer = answers.shift();
      if (answer === undefined) { res.writeHead(500); res.end('{}'); return; }
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ choices: [{ message: { content: answer } }] }));
    });
  });
  return new Promise(function (resolve) {
    server.listen(0, '127.0.0.1', function () { resolve({ server: server, calls: calls, port: server.address().port }); });
  });
}

async function testMainDispatch(root) {
  const settings = { vectorStorePath: path.join(root, 'main-db'), model: { baseUrl: 'http://127.0.0.1:9999/v1', model: 'fake', apiKey: '' } };
  const fake = await fakeModel([
    JSON.stringify({ style: 'counter', opener: [1, 2], prioritySlots: [2, 1, 3], preferredRange: 120,
      threats: [{ name: '威震华夏', reaction: 'dodge' }, { name: '千里单骑', reaction: 'interrupt' }],
      notes: '关羽突进霸体，站在突进距离外等他出手' }),
    JSON.stringify({ style: 'kite', prioritySlots: [3] }),
    '{"mode":"bait","range":180,"next":[2,9],"avoid":["千里单骑"],"ttl":1500,"why":"等他突进"}',
    '我觉得应该压上'
  ]);
  const logs = [];
  const options = {
    getSettings: function () { return settings; },
    getModel: function () { return { model: 'fake', baseUrl: 'http://127.0.0.1:' + fake.port + '/v1', apiKey: '' }; },
    log: function (event, value) { logs.push({ event: event, value: value }); },
    gameDataFile: GAME_DATA
  };
  try {
    const key = 'pk-s10026-e10011-l60-abc';
    const plan = await dispatchKnowledge({ kind: 'pk', action: 'plan', requestId: 'r1', profileKey: key,
      profile: PROFILE, mySoulId: 10026, enemySoulId: 10011, profileText: 'x' }, options);
    assert.strictEqual(plan.ok, true);
    assert.strictEqual(plan.source, 'ai');
    assert.deepStrictEqual(plan.matchup, { mySoul: '刘备', enemySoul: '关羽', knowledge: true });
    assert.strictEqual(plan.plan.style, 'counter');
    assert.deepStrictEqual(plan.plan.opener, [1, 2]);
    // 发给模型的内容包含双方知识库技能描述。
    const prompt = fake.calls[0].messages[1].content;
    assert.ok(prompt.indexOf('威震华夏') >= 0 && prompt.indexOf('致残') >= 0);
    assert.strictEqual(fake.calls[0].max_tokens, 900);
    assert.ok(logs.some(function (l) { return l.event === 'knowledge.game-data' && l.value.imported; }), '首次使用自动导入武魂知识库');

    // 同一对位第二次：本地缓存，不再调用模型。
    const cached = await dispatchKnowledge({ kind: 'pk', action: 'plan', requestId: 'r2', profileKey: key,
      profile: PROFILE, mySoulId: 10026, enemySoulId: 10011 }, options);
    assert.strictEqual(cached.source, 'local');
    assert.strictEqual(cached.plan.style, 'counter');
    assert.strictEqual(fake.calls.length, 1);
    // 不同敌方武魂不会误用缓存。
    const store = createLocalKnowledgeStore(settings.vectorStorePath);
    assert.strictEqual(store.findPKProfile('pk-s10026-e10012-l60-abc'), null);

    // 连输两场后重新分析，并带上战绩。
    await new Promise(function (resolve) { setTimeout(resolve, 5); });
    for (let i = 0; i < 2; i++) {
      const saved = await dispatchKnowledge({ kind: 'pk', action: 'finish', requestId: 'f' + i, profileKey: key,
        outcome: 'loss', summary: 'enemySoul=10011;taken=900', stats: { enemySoul: '10011', taken: 900, dealt: 300, junk: 'x' } }, options);
      assert.strictEqual(saved.ok, true);
    }
    const memories = store.recentPKMemories(key, 3);
    assert.strictEqual(memories[0].stats.taken, 900);
    assert.strictEqual(memories[0].stats.junk, undefined, '统计字段白名单');
    const replanned = await dispatchKnowledge({ kind: 'pk', action: 'plan', requestId: 'r3', profileKey: key,
      profile: PROFILE, mySoulId: 10026, enemySoulId: 10011 }, options);
    assert.strictEqual(replanned.source, 'ai');
    assert.strictEqual(replanned.plan.style, 'kite');
    assert.ok(fake.calls[1].messages[1].content.indexOf('"outcome":"loss"') >= 0);

    // 实时指挥：短提示、max_tokens 80、3 秒超时不重试；对位和方案放在 system 里便于前缀缓存。
    const cmd = await dispatchKnowledge({ kind: 'pk', action: 'command', requestId: 'c1', profileKey: key,
      matchup: '刘备 vs 关羽', slotsText: '1致残 2义剑', plan: replanned.plan,
      stateText: '我 血80%\n敌 血90% 正放:千里单骑(范围320)' }, options);
    assert.strictEqual(cmd.ok, true);
    assert.deepStrictEqual(cmd.intent, { mode: 'bait', range: 180, next: [2], avoid: ['千里单骑'], ttl: 1500, why: '等他突进' });
    const call = fake.calls[2];
    assert.strictEqual(call.max_tokens, 80);
    assert.ok(call.messages[0].content.indexOf('刘备 vs 关羽') >= 0);
    assert.strictEqual(call.messages[1].content, '我 血80%\n敌 血90% 正放:千里单骑(范围320)');
    assert.ok(!logs.some(function (l) { return l.event === 'model.start' && l.value.kind === 'pk-command'; }), '指挥调用不逐条写日志');
    const bad = await dispatchKnowledge({ kind: 'pk', action: 'command', requestId: 'c2', stateText: 'x' }, options);
    assert.strictEqual(bad.ok, false, '非 JSON 回答被拒绝');
    assert.strictEqual(fake.calls.length, 4, '失败不重试');

    // 模型不可用：开局返回基于知识库的启发式方案，而不是报错。
    const offline = await dispatchKnowledge({ kind: 'pk', action: 'plan', requestId: 'r4',
      profileKey: 'pk-s10026-e10012-l60-abc', profile: PROFILE, mySoulId: 10026, enemySoulId: 10012 },
      Object.assign({}, options, { getModel: function () { return null; } }));
    assert.strictEqual(offline.ok, true);
    assert.strictEqual(offline.source, 'heuristic');
    assert.strictEqual(offline.matchup.enemySoul, '张飞');
    assert.strictEqual(store.findPKProfile('pk-s10026-e10012-l60-abc'), null, '启发式方案不缓存，下次仍尝试模型');
    // 调整失败保持原方案：返回 ok=false。
    const adjustFail = await dispatchKnowledge({ kind: 'pk', action: 'adjust', requestId: 'a1', profileKey: key,
      profile: PROFILE, plan: replanned.plan, summary: {} }, Object.assign({}, options, { getModel: function () { return null; } }));
    assert.strictEqual(adjustFail.ok, false);
  } finally {
    fake.server.close();
  }
}


async function testReplayAndAdaptive() {
  let wall = 0;
  const replayCalls = [];
  const modes = [];
  let commandDelay = 480;
  const bridge = createPKAgentBridge({
    random: function () { return 0; }, now: function () { return wall; },
    invoke: function (payload) {
      if (payload.action === 'plan') {
        return Promise.resolve({ ok: true, phase: 'plan', source: 'ai',
          matchup: { mySoul: '刘备', enemySoul: '关羽' },
          plan: pkBrain.normalizePlan({ style: 'aggressive', prioritySlots: [1, 2] }, PROFILE),
          config: { commander: { enabled: true, rateMode: 'auto' }, replay: { enabled: true } } });
      }
      if (payload.action === 'command') {
        return Promise.resolve({ ok: true, phase: 'command', intent: { mode: 'press', ttl: 2000, why: '压上' },
          elapsedMs: commandDelay, usage: { prompt_tokens: 500, completion_tokens: 20 } });
      }
      if (payload.action === 'finish') return Promise.resolve({ ok: true, phase: 'finish' });
      return Promise.resolve({ ok: true });
    },
    replay: function (payload) { replayCalls.push(payload); return Promise.resolve({ ok: true }); },
    callResult: function () {}, status: function () {}, log: function () {}
  });
  const tick = function (extra) { return flashJson.parse(bridge.tick(flashJson.stringify(obs(extra), true))); };
  const flush = async function () { for (let i = 0; i < 4; i++) await new Promise(function (r) { setImmediate(r); }); };

  await bridge.request('r1-plan', flashJson.stringify({ action: 'plan', matchKey: 'r1', profileKey: 'k', profile: PROFILE }, true));
  assert.strictEqual(bridge.config().commander.rateMode, 'auto', '配置来自主控板');
  // 120 拍 → 两个 50 行批次 + 20 行留在内存。
  for (let i = 0; i < 120; i++) {
    wall = i * 10;
    tick({ matchKey: 'r1', now: 1000 + i * 100 });
  }
  await flush();
  const appends = replayCalls.filter(function (c) { return Array.isArray(c.rows); });
  assert.strictEqual(appends.length, 2, '按 50 行批量写入');
  assert.strictEqual(appends[0].rows.length, 50);
  const row = appends[0].rows[0];
  assert.strictEqual(row.o.v, 3, '回放行携带紧凑观测 v3');
  assert.ok(Array.isArray(row.a) && row.a.length === 4, '回放行携带动作');
  assert.strictEqual(row.s, 'rule');
  assert.ok(typeof row.o.mk === 'string');
  assert.ok(row.o.mk === 'r1');
  assert.strictEqual(bridge.stats().replay.rows, 120);

  // 结算：先补写剩余 20 行，再写元数据。
  await bridge.request('r1-finish', flashJson.stringify({ action: 'finish', matchKey: 'r1', profileKey: 'k',
    outcome: 'win', summary: 'round=1' }, true));
  await flush();
  const rest = replayCalls.filter(function (c) { return Array.isArray(c.rows) && c.rows.length === 20; });
  assert.strictEqual(rest.length, 1, '结算时补写剩余行');
  const metaCall = replayCalls.find(function (c) { return c.meta; });
  assert.ok(metaCall, '写了场次元数据');
  assert.strictEqual(metaCall.meta.outcome, 'win');
  assert.strictEqual(metaCall.meta.rows, 120);
  assert.strictEqual(metaCall.meta.souls.me, '10026');
  assert.strictEqual(metaCall.meta.souls.enemy, '10011');
  assert.strictEqual(metaCall.meta.stats.commands.sent, bridge.commandStats().sent);
  assert.strictEqual(metaCall.meta.config.commander.rateMode, 'auto');

  // 自适应：一次 1.6 秒的回答把 EMA 推过 800ms → 1Hz；再连续两次 2 秒 → 事件驱动。
  bridge.applyConfig({ commander: { enabled: true, rateMode: 'auto' } });
  commandDelay = 1600;
  wall += 600;
  tick({ matchKey: 'r1', now: 13000 });
  await flush();
  assert.strictEqual(bridge.commandStats().mode, '1Hz');
  // EMA 平滑，需要连续几次 2 秒的回答才会越过 1.5 秒阈值。
  commandDelay = 2000;
  for (let i = 0; i < 3; i++) {
    wall += 1200;
    tick({ matchKey: 'r1', now: 13500 + i * 500 });
    await flush();
  }
  assert.strictEqual(bridge.commandStats().mode, 'event', '延迟长期高于 1.5 秒转事件驱动');

  // 事件触发：掉血 ≥15% 时立即发一次，且不比最小间隔更密。
  const before = bridge.commandStats().sent + bridge.commandStats().applied;
  const sentBefore = bridge.stats().command.sent;
  wall += 300;
  tick({ matchKey: 'r1', now: 14100, me: { hp: 700 } });  // 1000 → 700，掉 30%
  await flush();
  assert.ok(bridge.stats().command.sent > sentBefore, '事件触发立即请求');
  assert.ok(bridge.commandStats().eventSends >= 1);
  wall += 100;
  const afterOne = bridge.commandStats().sent;
  tick({ matchKey: 'r1', now: 14200, me: { hp: 600 } });
  await flush();
  assert.strictEqual(bridge.commandStats().sent, afterOne, '事件受最小间隔限制');
  void before;

  // hz2 强制 2Hz；replay 关闭后不再写行。
  bridge.applyConfig({ commander: { enabled: true, rateMode: 'hz2' }, replay: { enabled: false } });
  assert.strictEqual(bridge.commandStats().mode, '2Hz');
  const rowsBefore = bridge.stats().replay.rows;
  const appendsBefore = replayCalls.filter(function (c) { return Array.isArray(c.rows); }).length;
  for (let i = 0; i < 60; i++) { wall += 100; tick({ matchKey: 'r1', now: 15000 + i * 100 }); }
  await flush();
  assert.strictEqual(bridge.stats().replay.rows, rowsBefore, '关闭后不再累计回放行');
  assert.strictEqual(replayCalls.filter(function (c) { return Array.isArray(c.rows); }).length, appendsBefore);
  void modes;
}

async function main() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'myt-pk-brain-'));
  try {
    const store = createLocalKnowledgeStore(path.join(root, 'db'));
    const imported = store.importGameData(GAME_DATA);
    assert.ok(imported.imported && imported.added > 100);
    assert.strictEqual(store.importGameData(GAME_DATA).upToDate, true, '同一版本只导入一次');
    testPlanNormalization();
    testHeuristicUsesKnowledge(store);
    testBrainDecisions();
    await testPreloadBridge();
    testIntent();
    await testCommander();
    await testReplayAndAdaptive();
    await testMainDispatch(root);
    console.log('[pk-brain-test] OK');
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
}

main().catch(function (error) { console.error(error); process.exit(1); });
