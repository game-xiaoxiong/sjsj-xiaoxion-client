'use strict';

// 出战武魂推荐（M5）：基于知识库的技能画像做对位与团队协同打分。
//
// 只做离线推荐，不改战斗数值：输入可选武魂与敌方武魂，输出推荐阵容与理由，
// 供登录器/设置页展示。对位胜率统计（data/pk-matchup-stats.json）存在时作为先验，
// 否则退化为纯知识库启发式，保证离线可用。
const fs = require('fs');
const path = require('path');

const CONTROL = /眩晕|晕眩|定身|击飞|浮空|冰冻|冻结|束缚|禁锢|沉默|恐惧|击倒|倒地|石化|麻痹|减速|击退|拉回|吸附/;
const MOBILITY = /冲刺|突进|位移|闪现|跃|跳|瞬移|冲锋|后撤|翻滚|遁/;
const RANGED = /射|远|直线|召唤|落下|追踪/;
const MULT = /攻击倍率(\d+)%/;

function num(value, fallback) {
  const n = Number(value);
  return Number.isFinite(n) ? n : fallback;
}

function loadKnowledge(file) {
  try {
    const data = JSON.parse(fs.readFileSync(file, 'utf8'));
    const souls = new Map();
    (data.records || []).forEach(function (record) {
      if (record.kind !== 'soul') return;
      souls.set(String(record.soulId), record);
    });
    return souls;
  } catch (_) {
    return new Map();
  }
}

// 从技能与文本提炼角色画像；数值统一归一化，便于比较。
function profileOf(record) {
  const skills = Array.isArray(record && record.skills) ? record.skills : [];
  const lines = String((record && record.text) || '').split('\n');
  // 知识库的技能描述（含控制/位移语义）写在 text 的逐行说明里，
  // 技能对象本身只有倍率/范围，按技能名回查对应的那一行。
  function descFor(name) {
    const key = String(name || '').trim();
    if (!key) return '';
    for (let i = 0; i < lines.length; i++) {
      if (lines[i].indexOf('] ' + key) >= 0) return lines[i];
    }
    return '';
  }
  let control = 0, mobility = 0, maxMult = 0, tank = 0, ranged = 0, actives = 0;
  let bestSlot = null;
  skills.forEach(function (skill) {
    const role = String(skill.role || '');
    const desc = descFor(skill.name);
    if (role === 'passive' || role === 'awake') {
      const text = String(skill.maxLevelText || '') + ' ' + desc;
      if (/MAX_HP|气血上限|DEF|防御/.test(text)) tank++;
    }
    if (role !== 'active' && role !== 'talent') return;
    actives++;
    const text = String(skill.maxLevelText || '') + ' ' + String(skill.name || '') + ' ' + desc;
    if (CONTROL.test(text)) control++;
    if (MOBILITY.test(text)) mobility++;
    const rangeX = num(String(skill.range || '').split(',')[0], 0);
    // 远程：命中描述含远程语义，或施法距离确实远（>=300）。
    if (RANGED.test(text) || Math.abs(rangeX) >= 300) ranged++;
    const found = MULT.exec(String(skill.maxLevelText || ''));
    const mult = found ? num(found[1], 0) / 100 : 0;
    if (mult > maxMult) { maxMult = mult; bestSlot = String(skill.name || ''); }
  });
  return {
    soulId: String(record.soulId),
    name: String(record.name || record.soulId),
    nation: String(record.nation || ''),
    weapon: String(record.weapon || ''),
    control: control,
    mobility: mobility,
    ranged: ranged,
    tank: tank,
    maxMult: maxMult,
    signature: bestSlot,
    tags: []
  };
}

function tagProfile(profile) {
  const tags = [];
  if (profile.control >= 3) tags.push('控制');
  if (profile.maxMult >= 4.5) tags.push('爆发');
  if (profile.mobility >= 2) tags.push('机动');
  if (profile.ranged >= 3) tags.push('远程');
  if (profile.tank >= 3) tags.push('生存');
  if (!tags.length) tags.push('均衡');
  profile.tags = tags;
  return profile;
}

// 对位分：敌方画像决定我方该补什么。
function counterScore(me, enemy) {
  let score = 0;
  const reasons = [];
  if (!enemy) {
    score += (me.control + me.mobility + me.maxMult) / 3;
    return { score: score, reasons: ['无对手信息，按综合强度排序'] };
  }
  if (enemy.control >= 2 && (me.mobility >= 1 || me.ranged >= 1)) {
    score += 2;
    reasons.push('对手控制多，机动/远程可拉开身位');
  }
  if (enemy.maxMult >= 3.5 && me.control >= 1) {
    score += 2;
    reasons.push('对手爆发高，控制可打断起手');
  }
  if (enemy.tank >= 2 && me.maxMult >= 3.0) {
    score += 1.5;
    reasons.push('对手偏肉，需要高倍率输出');
  }
  if (enemy.ranged >= 2 && me.mobility >= 1) {
    score += 1;
    reasons.push('对手远程，位移可贴近');
  }
  // 基础强度（谨慎使用，避免只看数值）。
  score += Math.min(2, me.maxMult / 2) + Math.min(1.5, me.control * 0.5);
  if (!reasons.length) reasons.push('按技能强度与命中方式择优');
  return { score: score, reasons: reasons };
}

// 团队协同：控制/输出/生存三角平衡，重叠不重复计分。
function synergy(profiles) {
  const roles = { control: 0, damage: 0, tank: 0, mobility: 0 };
  profiles.forEach(function (p) {
    if (p.control >= 1) roles.control++;
    if (p.maxMult >= 3.0) roles.damage++;
    if (p.tank >= 1) roles.tank++;
    if (p.mobility >= 1) roles.mobility++;
  });
  const size = Math.max(1, profiles.length);
  let score = 0;
  if (roles.control) score += 1.5;
  if (roles.damage) score += 1.5;
  if (roles.tank) score += 1;
  if (roles.mobility) score += 0.8;
  // 同职能过载扣分：例如三人都是纯输出。
  if (roles.control === 0) score -= 1;
  if (roles.damage === size) score -= 1.5;
  return { score: Math.round(score * 100) / 100, roles: roles };
}

function createSoulRecommender(options) {
  const settings = options || {};
  // 随程序发布的武魂/星魂种子数据
  const file = settings.knowledgePath || path.join(__dirname, '..', 'data', 'game-data.json');
  const matchupFile = settings.matchupPath || path.join(__dirname, '..', 'data', 'pk-matchup-stats.json');
  let souls = loadKnowledge(file);
  let matchup = {};
  try {
    matchup = JSON.parse(fs.readFileSync(matchupFile, 'utf8'));
  } catch (_) { matchup = {}; }

  function profile(soulId) {
    const record = souls.get(String(soulId));
    if (!record) return tagProfile({ soulId: String(soulId), name: String(soulId), nation: '', weapon: '',
      control: 0, mobility: 0, ranged: 0, tank: 0, maxMult: 0, signature: '', tags: [] });
    return tagProfile(profileOf(record));
  }

  function winRate(mySoul, enemySoul) {
    const my = matchup[String(mySoul)];
    if (!my) return null;
    const value = my[String(enemySoul)];
    return Number.isFinite(Number(value)) ? Number(value) : null;
  }

  // 推荐阵容：对位分 + 团队协同（贪心选补位最优的一个）。
  function recommend(available, enemySoul, size) {
    const wanted = Math.max(1, Math.min(3, Number(size) || 3));
    const enemy = enemySoul != null ? profile(enemySoul) : null;
    const pool = (Array.isArray(available) ? available : Array.from(souls.keys())).map(function (id) {
      const p = profile(id);
      const counter = counterScore(p, enemy);
      const prior = enemySoul != null ? winRate(p.soulId, enemySoul) : null;
      return { profile: p, counter: counter, prior: prior };
    });
    const picked = [];
    const remain = pool.slice();
    while (picked.length < wanted && remain.length) {
      let bestIndex = -1, bestValue = -Infinity, bestReasons = [];
      for (let i = 0; i < remain.length; i++) {
        const candidate = remain[i];
        const teamProfiles = picked.map(function (p) { return p.profile; }).concat([candidate.profile]);
        const team = synergy(teamProfiles);
        let value = candidate.counter.score + team.score;
        if (candidate.prior != null) value += (candidate.prior - 0.5) * 4; // 历史对位先验
        // 多样性：同武器/同国家降权，避免推荐三个几乎一样的武魂。
        picked.forEach(function (entry) {
          if (entry.profile.weapon && entry.profile.weapon === candidate.profile.weapon) value -= 1.2;
          if (entry.profile.nation && entry.profile.nation === candidate.profile.nation) value -= 0.6;
        });
        if (value > bestValue) { bestValue = value; bestIndex = i; bestReasons = candidate.counter.reasons; }
      }
      const chosen = remain.splice(bestIndex, 1)[0];
      chosen.team = synergy(picked.map(function (p) { return p.profile; }).concat([chosen.profile]));
      chosen.reasons = bestReasons;
      picked.push(chosen);
    }
    const team = synergy(picked.map(function (p) { return p.profile; }));
    return {
      enemy: enemy ? { soulId: enemy.soulId, name: enemy.name, tags: enemy.tags } : null,
      team: picked.map(function (entry) {
        return {
          soulId: entry.profile.soulId,
          name: entry.profile.name,
          tags: entry.profile.tags,
          weapon: entry.profile.weapon,
          stats: { control: entry.profile.control, mobility: entry.profile.mobility,
                   ranged: entry.profile.ranged, tank: entry.profile.tank, maxMult: entry.profile.maxMult },
          score: Math.round((entry.counter.score + entry.team.score) * 100) / 100,
          prior: entry.prior,
          reasons: entry.reasons
        };
      }),
      synergy: team
    };
  }

  return { profile: profile, recommend: recommend, synergy: synergy, souls: souls };
}

module.exports = { createSoulRecommender: createSoulRecommender, profileOf: profileOf, synergy: synergy };
