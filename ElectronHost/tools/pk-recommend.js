'use strict';

// 出战武魂推荐 CLI（M5）。
//
//   node tools/pk-recommend.js --enemy <武魂ID> [--pool 10026,10027,...] [--size 3]
//   node tools/pk-recommend.js --profile <武魂ID>
//   node tools/pk-recommend.js --list [--limit 20]
//
// 不传 --pool 时在全部 148 武魂中推荐；输出可直接照着选人。
const path = require('path');
const { createSoulRecommender } = require('../src/pk-soul-recommender');

function arg(name, fallback) {
  const index = process.argv.indexOf('--' + name);
  return index >= 0 && process.argv[index + 1] ? process.argv[index + 1] : fallback;
}

function has(name) {
  return process.argv.indexOf('--' + name) >= 0;
}

function pad(text, width) {
  const value = String(text == null ? '' : text);
  let len = 0;
  for (let i = 0; i < value.length; i++) len += value.charCodeAt(i) > 127 ? 2 : 1;
  return value + ' '.repeat(Math.max(0, width - len));
}

function main() {
  const recommender = createSoulRecommender({ knowledgePath: path.join(__dirname, '..', 'maiyatang-knowledge.json') });
  const json = has('json');

  if (has('profile')) {
    const profile = recommender.profile(arg('profile'));
    if (json) { console.log(JSON.stringify(profile, null, 2)); return; }
    console.log(profile.name + '（' + profile.soulId + '）' + profile.nation + ' ' + profile.weapon);
    console.log('标签：' + profile.tags.join('、'));
    console.log('控制 ' + profile.control + '  机动 ' + profile.mobility + '  远程 ' + profile.ranged
      + '  生存 ' + profile.tank + '  最高倍率 ' + profile.maxMult.toFixed(2) + '（' + profile.signature + '）');
    return;
  }

  if (has('list')) {
    const limit = Math.max(1, Number(arg('limit', 20)) || 20);
    const ids = Array.from(recommender.souls.keys()).slice(0, limit);
    ids.forEach(function (id) {
      const p = recommender.profile(id);
      console.log(pad(p.soulId, 10) + pad(p.name, 12) + p.tags.join('、'));
    });
    return;
  }

  const enemy = arg('enemy');
  const size = Number(arg('size', 3)) || 3;
  const poolArg = arg('pool');
  const pool = poolArg ? poolArg.split(',').map(function (v) { return v.trim(); }).filter(Boolean) : null;
  const result = recommender.recommend(pool, enemy, size);
  if (json) { console.log(JSON.stringify(result, null, 2)); return; }
  if (result.enemy) {
    console.log('对手：' + result.enemy.name + '（' + result.enemy.soulId + '）  ' + result.enemy.tags.join('、'));
  } else {
    console.log('对手：未指定（按综合强度推荐）');
  }
  console.log('推荐阵容：');
  result.team.forEach(function (entry, index) {
    console.log('  ' + (index + 1) + '. ' + pad(entry.name, 12) + pad(entry.tags.join('/'), 18)
      + ' 分 ' + String(entry.score).padEnd(6) + (entry.prior != null ? ' 历史胜率 ' + Math.round(entry.prior * 100) + '%' : ''));
    entry.reasons.forEach(function (reason) { console.log('       · ' + reason); });
  });
  console.log('协同：控制 ' + result.synergy.roles.control + '  输出 ' + result.synergy.roles.damage
    + '  生存 ' + result.synergy.roles.tank + '  机动 ' + result.synergy.roles.mobility
    + '  评分 ' + result.synergy.score);
}

if (require.main === module) {
  try {
    main();
  } catch (error) {
    console.error('[pk-recommend] ' + (error && error.message || error));
    process.exit(1);
  }
}
