'use strict';

// node tools/test-pk-squad.js
// M5：出战推荐（知识库画像/对位/协同）与小队协同（目标分配/角色/站位）。
const assert = require('assert');
const path = require('path');
const { createSoulRecommender } = require('../src/pk-soul-recommender');
const { createPKSquad } = require('../src/pk-squad');

function testSoulRecommender() {
  const recommender = createSoulRecommender({ knowledgePath: path.join(__dirname, '..', 'maiyatang-knowledge.json') });
  const souls = recommender.souls;
  assert.ok(souls.size >= 100, '知识库应加载至少 100 个武魂，实际 ' + souls.size);

  // 画像：刘备有控制与爆发（致残/义剑），不应该是空标签。
  const liubei = recommender.profile('10026');
  assert.strictEqual(liubei.name, '刘备');
  assert.ok(liubei.control >= 1, '刘备应识别出控制技能');
  assert.ok(liubei.maxMult >= 3.0, '刘备应有高倍率技能');
  assert.ok(liubei.tags.length >= 1, '标签不能为空');

  // 未知武魂：不崩溃，返回默认画像。
  const unknown = recommender.profile('999999999');
  assert.ok(unknown && unknown.tags.length >= 1);

  // 推荐：默认 3 人，理由非空，分数有限。
  const rec = recommender.recommend(null, '10026', 3);
  assert.strictEqual(rec.team.length, 3);
  rec.team.forEach(function (entry) {
    assert.ok(entry.name, '推荐项应有名称');
    assert.ok(Number.isFinite(entry.score), '推荐分应为有限数');
    assert.ok(Array.isArray(entry.reasons) && entry.reasons.length >= 1, '推荐应给出理由');
    assert.ok(entry.stats && Number.isFinite(entry.stats.maxMult), '推荐应带关键数值');
  });
  // 三人不应重复。
  const ids = rec.team.map(function (t) { return t.soulId; });
  assert.strictEqual(new Set(ids).size, ids.length, '推荐阵容不应重复武魂');

  // 指定可选池时只在池内选。
  const pool = ['10026', '10027', '10028', '10029'];
  const limited = recommender.recommend(pool, null, 2);
  assert.strictEqual(limited.team.length, 2);
  limited.team.forEach(function (t) { assert.ok(pool.includes(t.soulId), '只能在候选池内推荐：' + t.soulId); });

  // 对位理由：面对高控制对手时，应给出可解释的应对理由。
  const enemy = recommender.profile('10026');
  assert.ok(enemy.control >= 1);
  const counter = recommender.recommend(pool, '10026', 1);
  assert.ok(counter.team[0].reasons.length >= 1);

  // 协同：三角平衡分高于纯输出。
  const balanced = recommender.synergy([
    { control: 2, maxMult: 2.0, tank: 0, mobility: 0 },
    { control: 0, maxMult: 4.5, tank: 0, mobility: 0 },
    { control: 0, maxMult: 1.0, tank: 2, mobility: 0 }
  ]);
  const allDamage = recommender.synergy([
    { control: 0, maxMult: 4.5, tank: 0, mobility: 0 },
    { control: 0, maxMult: 4.2, tank: 0, mobility: 0 },
    { control: 0, maxMult: 4.0, tank: 0, mobility: 0 }
  ]);
  assert.ok(balanced.score > allDamage.score, '平衡阵容协同分应高于纯输出');
  return '推荐 ' + rec.team.map(function (t) { return t.name; }).join('/');
}

function testSquad() {
  const squad = createPKSquad();
  const members = [
    { id: 'a1', hpPct: 80, x: 400, y: 360, targets: [
      { id: 'e1', hpPct: 20, threat: 0.6, distance: 120 },
      { id: 'e2', hpPct: 90, threat: 0.9, distance: 200 }
    ] },
    { id: 'a2', hpPct: 55, x: 420, y: 380, targets: [
      { id: 'e1', hpPct: 20, threat: 0.6, distance: 140 },
      { id: 'e2', hpPct: 90, threat: 0.9, distance: 260 }
    ] },
    { id: 'a3', hpPct: 100, x: 440, y: 400, targets: [
      { id: 'e2', hpPct: 90, threat: 0.9, distance: 180 }
    ] }
  ];
  const assignments = squad.assign(members);
  assert.strictEqual(assignments.length, 3);
  // 集火目标应是 e1（残血 + 距离近的综合分最高）。
  const focus = squad.chooseFocus(members);
  assert.strictEqual(String(focus.id), 'e1');
  // 有集火标记的成员至少一个，且目标一致。
  const focused = assignments.filter(function (a) { return a.focus; });
  assert.ok(focused.length >= 1, '应有成员集火同一目标');
  focused.forEach(function (a) { assert.strictEqual(String(a.target), 'e1'); });
  // 角色分配：血量最高的 a3 拿坦克位，其余有控制位。
  const roleOf = {};
  assignments.forEach(function (a) { roleOf[a.id] = a.role; });
  assert.strictEqual(roleOf.a3, 'tank', '血量最高应担任坦克位');
  assert.strictEqual(Object.values(roleOf).filter(function (r) { return r === 'control'; }).length, 1, '应有一个控制位');
  assert.strictEqual(Object.values(roleOf).filter(function (r) { return r === 'damage'; }).length, 1, '应有一个输出位');

  // 空输入不崩溃。
  assert.deepStrictEqual(squad.assign([]), []);
  assert.deepStrictEqual(squad.assign(null), []);
  assert.deepStrictEqual(squad.assign([{ id: 'x', targets: [] }]), []);
  assert.strictEqual(squad.chooseFocus([]), null);

  // 站位：两人过近时给出横向拉开建议。
  const spacing = squad.spacing([
    { id: 'a1', x: 400, y: 360 },
    { id: 'a2', x: 410, y: 360 },
    { id: 'a3', x: 700, y: 360 }
  ], 120);
  const a1 = spacing.find(function (s) { return s.id === 'a1'; });
  const a3 = spacing.find(function (s) { return s.id === 'a3'; });
  assert.ok(a1.move, '过近应给出移动建议');
  assert.strictEqual(a1.nearest, 'a2');
  assert.strictEqual(a3.move, null, '远离队友无需移动');
  return '集火 ' + focus.id + ' 角色 ' + JSON.stringify(roleOf);
}

function main() {
  const recommender = testSoulRecommender();
  const squad = testSquad();
  console.log('[pk-squad-test] OK  ' + recommender + '  ' + squad);
}

if (require.main === module) {
  try {
    main();
  } catch (error) {
    console.error('[pk-squad-test] FAIL ' + (error && error.message || error));
    if (error && error.stack) console.error(error.stack);
    process.exit(1);
  }
}
