'use strict';

// Small, dependency-free local vector store. Text is converted to a hashed
// character n-gram vector (suitable for Chinese prompts); server-authoritative
// answers are stored with the vector and never leave this directory.
//
// 知识库文件命名约定（统一目录下）：
//   dati-knowledge.json     - 答题器
//   pk-knowledge.json       - 校场 PK
//   dungeon-knowledge.json  - 副本/日常
//   {feature}-knowledge.json - 未来其它功能
const fs = require('fs');
const path = require('path');
const pkBrain = require('./pk-brain');

const DIMENSIONS = 384;
const MAX_RECORDS = 12000;
const MAX_FILE_BYTES = 24 * 1024 * 1024;

// 标准知识库文件名映射
const FEATURE_FILES = {
  quiz: 'dati-knowledge.json',
  pk: 'pk-knowledge.json',
  dungeon: 'dungeon-knowledge.json'
};

function normalize(value) {
  return String(value || '').normalize('NFKC').toLowerCase()
    .replace(/[\s\p{P}\p{S}]+/gu, '');
}

function textOf(record) {
  if (record.kind === 'quiz') {
    return String(record.question || '') + '\n' + (Array.isArray(record.choices) ? record.choices.join('\n') : '');
  }
  if (record.kind === 'pk_profile') {
    return String(record.profileKey || '') + '\n' + String(record.profileText || '');
  }
  if (record.kind === 'pk_memory') {
    return String(record.profileKey || '') + '\n' + String(record.summary || '');
  }
  if (record.kind === 'soul' || record.kind === 'star_skill') {
    return String(record.name || '') + '\n' + String(record.text || '');
  }
  return String(record.clue || record.hint || '');
}

const KINDS = ['quiz', 'hide', 'pk_profile', 'pk_memory', 'soul', 'star_skill'];
// Game-data kinds are re-imported from cfg.data; replace by stable key, not by text.
const KEYED_KINDS = ['soul', 'star_skill'];

function hashToken(token) {
  let h = 2166136261;
  for (let i = 0; i < token.length; i++) {
    h ^= token.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return h >>> 0;
}

function vectorize(value) {
  const text = normalize(value);
  const counts = Object.create(null);
  const chars = Array.from(text);
  const add = function (token, weight) {
    if (!token) return;
    const h = hashToken(token);
    const index = h % DIMENSIONS;
    const sign = (h & 0x80000000) ? -1 : 1;
    counts[index] = (counts[index] || 0) + sign * weight;
  };
  for (let i = 0; i < chars.length; i++) {
    add(chars[i], 0.45);
    if (i + 1 < chars.length) add(chars[i] + chars[i + 1], 1);
    if (i + 2 < chars.length) add(chars[i] + chars[i + 1] + chars[i + 2], 0.4);
  }
  const vector = new Array(DIMENSIONS);
  let normSq = 0;
  for (let i = 0; i < DIMENSIONS; i++) {
    vector[i] = counts[i] || 0;
    normSq += vector[i] * vector[i];
  }
  const norm = Math.sqrt(normSq) || 1;
  for (let i = 0; i < vector.length; i++) vector[i] /= norm;
  return vector;
}

function cosine(a, b) {
  if (!Array.isArray(a) || !Array.isArray(b) || a.length !== DIMENSIONS || b.length !== DIMENSIONS) return 0;
  let score = 0;
  for (let i = 0; i < DIMENSIONS; i++) score += Number(a[i]) * Number(b[i]);
  return score;
}

// 只保留战术大脑 summary() 的已知字段，避免把任意对象写进知识库。
function pkStats(value) {
  if (!value || typeof value !== 'object') return null;
  const n = function (v) { const x = Number(v); return Number.isFinite(x) ? Math.round(x * 100) / 100 : 0; };
  const pairs = function (list) {
    return (Array.isArray(list) ? list : []).slice(0, 5).map(function (item) {
      return { name: String(item && item.name || '').slice(0, 24), amount: n(item && item.amount) };
    });
  };
  const skillUse = {};
  if (value.skillUse && typeof value.skillUse === 'object') {
    for (let slot = 1; slot <= 6; slot++) if (value.skillUse[slot]) skillUse[slot] = n(value.skillUse[slot]);
  }
  return {
    enemySoul: String(value.enemySoul || '').slice(0, 20),
    planSource: String(value.planSource || '').slice(0, 20),
    style: String(value.style || '').slice(0, 20),
    durationMs: n(value.durationMs), dealt: n(value.dealt), taken: n(value.taken), dodges: n(value.dodges),
    hpRatio: n(value.hpRatio), enemyHpRatio: n(value.enemyHpRatio), adjustments: n(value.adjustments),
    skillUse: skillUse, dealtBy: pairs(value.dealtBy), takenBy: pairs(value.takenBy)
  };
}

function safeRecord(record) {
  if (!record || !KINDS.includes(record.kind)) return null;
  const text = textOf(record).trim();
  if (!text) return null;
  if (record.kind === 'quiz') {
    const answerIndex = Number(record.answerIndex);
    if (!Number.isInteger(answerIndex) || answerIndex < 1 || answerIndex > 4) return null;
    const choices = Array.isArray(record.choices)
      ? record.choices.slice(0, 4).map(function (v) { return String(v || '').slice(0, 500); })
      : [];
    return {
      kind: 'quiz',
      questionId: Number(record.questionId) || 0,
      question: String(record.question || '').slice(0, 1500),
      choices: choices,
      answerIndex: answerIndex,
      answerText: String(record.answerText || choices[answerIndex - 1] || '').slice(0, 500),
      learnedAt: Number(record.learnedAt) || Date.now(),
      vector: vectorize(String(record.question || '') + '\n' + choices.join('\n'))
    };
  }
  if (record.kind === 'pk_profile') {
    const profileText = String(record.profileText || '').slice(0, 12000);
    const profile = record.profile && typeof record.profile === 'object' ? record.profile : {};
    const plan = pkBrain.normalizePlan(record.plan, profile);
    return {
      kind: 'pk_profile',
      profileKey: String(record.profileKey || '').slice(0, 180),
      profileText: profileText,
      profile: profile,
      plan: plan,
      learnedAt: Number(record.learnedAt) || Date.now(),
      vector: vectorize(String(record.profileKey || '') + '\n' + profileText)
    };
  }
  if (record.kind === 'pk_memory') {
    const summary = String(record.summary || '').slice(0, 3000);
    return {
      kind: 'pk_memory',
      profileKey: String(record.profileKey || '').slice(0, 180),
      outcome: String(record.outcome || 'unknown').slice(0, 20),
      summary: summary,
      stats: pkStats(record.stats),
      actions: Array.isArray(record.actions) ? record.actions.slice(0, 80).map(function (action) {
        action = action && typeof action === 'object' ? action : {};
        return {
          attack: ['j', 'kj', 'skill', 'wait'].indexOf(String(action.attack)) >= 0
            ? String(action.attack) : 'wait',
          slot: Math.max(0, Math.min(6, Number(action.slot) || 0)),
          dx: Math.max(-1, Math.min(1, Number(action.dx) || 0)),
          dy: Math.max(-1, Math.min(1, Number(action.dy) || 0))
        };
      }) : [],
      learnedAt: Number(record.learnedAt) || Date.now(),
      vector: vectorize(String(record.profileKey || '') + '\n' + summary)
    };
  }
  if (record.kind === 'soul' || record.kind === 'star_skill') {
    const key = String(record.key || '').slice(0, 60);
    if (!key) return null;
    const name = String(record.name || '').slice(0, 60);
    const body = String(record.text || '').slice(0, 8000);
    // Char n-gram vectors of an 1-2k char document drown short queries; index the
    // name and skill names only (full text is still stored and returned).
    const skillNames = Array.isArray(record.skills)
      ? record.skills.map(function (s) { return String(s && s.name || ''); }).join(' ') : '';
    const indexText = record.kind === 'soul' ? name + ' ' + name + ' ' + skillNames
      : name + ' ' + name + ' ' + body.split('\n').slice(1, 2).join(' ');
    const item = {
      kind: record.kind,
      key: key,
      name: name,
      text: body,
      learnedAt: Number(record.learnedAt) || Date.now(),
      vector: vectorize(indexText)
    };
    if (record.kind === 'soul') {
      item.soulId = String(record.soulId || '').slice(0, 20);
      item.aliasIds = Array.isArray(record.aliasIds)
        ? record.aliasIds.slice(0, 100).map(function (v) { return String(v).slice(0, 20); }) : [];
      item.nation = String(record.nation || '').slice(0, 10);
      item.weapon = String(record.weapon || '').slice(0, 40);
      item.skills = Array.isArray(record.skills) ? record.skills.slice(0, 40) : [];
    } else {
      item.group = String(record.group || '').slice(0, 20);
    }
    return item;
  }
  return {
    kind: 'hide',
    clue: String(record.clue || record.hint || '').slice(0, 1500),
    type: Number(record.type) || 0,
    info: Number(record.info) || 0,
    answerText: String(record.answerText || '').slice(0, 1000),
    suggestion: String(record.suggestion || '').slice(0, 1000),
    source: String(record.source || 'observed').slice(0, 30),
    learnedAt: Number(record.learnedAt) || Date.now(),
    vector: vectorize(String(record.clue || record.hint || ''))
  };
}

function createKnowledgeStore(file) {
  function readRecords() {
    try {
      const stat = fs.statSync(file);
      if (stat.size > MAX_FILE_BYTES) return [];
      const data = JSON.parse(fs.readFileSync(file, 'utf8'));
      if (!data || data.version !== 1 || !Array.isArray(data.records)) return [];
      return data.records.filter(function (r) {
        return r && KINDS.includes(r.kind)
          && Array.isArray(r.vector) && r.vector.length === DIMENSIONS;
      });
    } catch (_) {
      return [];
    }
  }

  function writeRecords(records) {
    fs.mkdirSync(path.dirname(file), { recursive: true });
    let rows = records.slice(-MAX_RECORDS);
    let value = { version: 1, updatedAt: Date.now(), records: rows };
    let serialized = JSON.stringify(value);
    while (rows.length > 0 && Buffer.byteLength(serialized, 'utf8') > MAX_FILE_BYTES) {
      rows = rows.slice(1);
      value = { version: 1, updatedAt: Date.now(), records: rows };
      serialized = JSON.stringify(value);
    }
    const temp = file + '.tmp';
    fs.writeFileSync(temp, serialized, { encoding: 'utf8', mode: 0o600 });
    fs.renameSync(temp, file);
    return value.records.length;
  }

  function search(kind, query, minimumScore) {
    const needle = vectorize(query);
    const threshold = Number(minimumScore) || (kind === 'quiz' ? 0.90
      : (kind === 'pk_profile' ? 0.995 : 0.78));
    let best = null;
    let bestScore = -1;
    const records = readRecords();
    for (let i = 0; i < records.length; i++) {
      const row = records[i];
      if (row.kind !== kind) continue;
      const score = cosine(needle, row.vector);
      if (score > bestScore) { best = row; bestScore = score; }
    }
    if (!best || bestScore < threshold) return null;
    const result = {
      kind: best.kind,
      score: Math.round(bestScore * 1000) / 1000,
      learnedAt: best.learnedAt,
      source: 'local'
    };
    if (kind === 'quiz') {
      result.answerIndex = best.answerIndex;
      result.answerText = best.answerText;
      result.question = best.question;
      result.choices = best.choices;
    } else if (kind === 'hide') {
      result.type = best.type;
      result.info = best.info;
      result.answerText = best.answerText;
      result.suggestion = best.suggestion || '';
      result.clue = best.clue;
    } else if (kind === 'pk_profile') {
      result.profileKey = best.profileKey;
      result.profile = best.profile;
      result.plan = best.plan;
      result.profileText = best.profileText;
    } else if (kind === 'pk_memory') {
      result.profileKey = best.profileKey;
      result.outcome = best.outcome;
      result.summary = best.summary;
      result.actions = best.actions;
    } else if (KEYED_KINDS.includes(kind)) {
      Object.assign(result, gameRecord(best));
    }
    return result;
  }

  function gameRecord(row) {
    const out = { kind: row.kind, key: row.key, name: row.name, text: row.text };
    if (row.kind === 'soul') {
      out.soulId = row.soulId;
      out.aliasIds = row.aliasIds;
      out.nation = row.nation;
      out.weapon = row.weapon;
      out.skills = row.skills;
    } else {
      out.group = row.group;
    }
    return out;
  }

  // Exact lookup by in-game soulID (variant/skin IDs resolve through aliasIds).
  function getSoul(soulId) {
    const wanted = String(soulId || '');
    if (!wanted) return null;
    const records = readRecords();
    for (let i = 0; i < records.length; i++) {
      const r = records[i];
      if (r.kind === 'soul' && (r.soulId === wanted || (r.aliasIds || []).indexOf(wanted) >= 0)) {
        return gameRecord(r);
      }
    }
    return null;
  }

  // Bulk upsert for re-imports: one read/write instead of one per record.
  function learnMany(inputs) {
    const records = readRecords();
    const keyed = Object.create(null);
    records.forEach(function (r, i) {
      if (KEYED_KINDS.includes(r.kind)) keyed[r.kind + '|' + r.key] = i;
    });
    let added = 0;
    let replaced = 0;
    let rejected = 0;
    (Array.isArray(inputs) ? inputs : []).forEach(function (input) {
      const item = safeRecord(input);
      if (!item || !KEYED_KINDS.includes(item.kind)) { rejected++; return; }
      const id = item.kind + '|' + item.key;
      if (keyed[id] !== undefined) { records[keyed[id]] = item; replaced++; }
      else { keyed[id] = records.length; records.push(item); added++; }
    });
    return { count: writeRecords(records), added: added, replaced: replaced, rejected: rejected };
  }

  function learn(input) {
    const item = safeRecord(input);
    if (!item) throw new Error('无效的本地知识记录');
    const records = readRecords();
    const fingerprint = normalize(textOf(item));
    const keyed = KEYED_KINDS.includes(item.kind);
    // 每场 PK 经验都单独保留（摘要可能相同），同一对位只留最近 20 场，避免挤掉题库。
    if (item.kind === 'pk_memory') {
      const same = [];
      records.forEach(function (r, i) { if (r.kind === 'pk_memory' && r.profileKey === item.profileKey) same.push(i); });
      const drop = same.slice(0, Math.max(0, same.length - 19));
      const kept = records.filter(function (_, i) { return drop.indexOf(i) < 0; });
      kept.push(item);
      return { count: writeRecords(kept), kind: item.kind };
    }
    let found = -1;
    for (let i = records.length - 1; i >= 0; i--) {
      if (records[i].kind === item.kind && (keyed ? records[i].key === item.key
        : normalize(textOf(records[i])) === fingerprint)) {
        found = i;
        break;
      }
    }
    if (found >= 0) records[found] = item;
    else records.push(item);
    return { count: writeRecords(records), kind: item.kind };
  }

  function status() {
    const records = readRecords();
    return {
      count: records.length,
      quizCount: records.filter(function (r) { return r.kind === 'quiz'; }).length,
      hideCount: records.filter(function (r) { return r.kind === 'hide'; }).length,
      pkProfileCount: records.filter(function (r) { return r.kind === 'pk_profile'; }).length,
      pkMemoryCount: records.filter(function (r) { return r.kind === 'pk_memory'; }).length,
      soulCount: records.filter(function (r) { return r.kind === 'soul'; }).length,
      starSkillCount: records.filter(function (r) { return r.kind === 'star_skill'; }).length,
      file: file
    };
  }

  function recentPKMemories(profileKey, limit) {
    const wanted = String(profileKey || '');
    const max = Math.max(0, Math.min(20, Number(limit) || 5));
    return readRecords().filter(function (r) {
      return r.kind === 'pk_memory' && r.profileKey === wanted;
    }).sort(function (a, b) {
      return Number(b.learnedAt) - Number(a.learnedAt);
    }).slice(0, max).map(function (r) {
      return { outcome: r.outcome, summary: r.summary, stats: r.stats || null, actions: r.actions, learnedAt: r.learnedAt };
    });
  }

  // 对位方案按完整 profileKey（我方武魂+技能配置+敌方武魂）精确命中，不用相似度：
  // 相似度 0.995 也可能把“打关羽”的方案拿去“打孙策”。
  function findPKProfile(profileKey) {
    const wanted = String(profileKey || '');
    if (!wanted) return null;
    const records = readRecords();
    for (let i = records.length - 1; i >= 0; i--) {
      const r = records[i];
      if (r.kind === 'pk_profile' && r.profileKey === wanted) {
        return { kind: r.kind, profileKey: r.profileKey, profile: r.profile, plan: r.plan,
          learnedAt: r.learnedAt, source: 'local' };
      }
    }
    return null;
  }

  // 把随程序发布的武魂/星魂知识库（*-knowledge.json 的 soul/star_skill 记录）
  // 合并进当前向量库。按 key upsert，不动答题/PK 经验；同一版本只导入一次。
  function importGameData(sourceFile) {
    let data;
    try { data = JSON.parse(fs.readFileSync(sourceFile, 'utf8')); }
    catch (error) { return { imported: false, error: 'read ' + sourceFile + ': ' + error.message }; }
    if (!data || data.version !== 1 || !Array.isArray(data.records)) {
      return { imported: false, error: 'unsupported knowledge file' };
    }
    const rows = data.records.filter(function (r) { return r && KEYED_KINDS.includes(r.kind); });
    const version = String(Number(data.updatedAt) || 0) + ':' + rows.length;
    const marker = path.join(path.dirname(file), '.game-data-version');
    let current = '';
    try { current = fs.readFileSync(marker, 'utf8').trim(); } catch (_) { /* first import */ }
    const have = readRecords().filter(function (r) { return r.kind === 'soul'; }).length;
    if (current === version && have > 0) return { imported: false, upToDate: true, version: version };
    const result = learnMany(rows.map(function (r) {
      const copy = Object.assign({}, r);
      delete copy.vector;
      return copy;
    }));
    fs.writeFileSync(marker, version, 'utf8');
    return Object.assign({ imported: true, version: version }, result);
  }

  return { search: search, learn: learn, learnMany: learnMany, status: status,
    recentPKMemories: recentPKMemories, getSoul: getSoul, findPKProfile: findPKProfile,
    importGameData: importGameData };
}

// 记录 kind → 知识库功能的路由。
// 答题/躲猫猫/武魂星魂放答题库；PK 方案与经验放 PK 库。
function featureForKind(kind) {
  if (kind === 'pk_profile' || kind === 'pk_memory') return 'pk';
  if (kind === 'soul' || kind === 'star_skill') return 'pk'; // 武魂/星魂主要供 PK 使用
  return 'quiz'; // quiz / hide
}

// 为每个功能创建独立的知识库存储；同时暴露统一门面，
// 按 kind 自动路由到对应文件（dati-knowledge.json / pk-knowledge.json / ...）。
function createLocalKnowledgeStore(directory) {
  const baseDir = String(directory || '');
  const stores = Object.create(null);

  function getStore(feature) {
    if (stores[feature]) return stores[feature];
    const fileName = FEATURE_FILES[feature] || (feature + '-knowledge.json');
    const file = path.join(baseDir, fileName);
    stores[feature] = createKnowledgeStore(file);
    return stores[feature];
  }

  function featureStoreForKind(kind) {
    return getStore(featureForKind(kind));
  }

  // 按 kind 路由的统一接口（保持旧调用方不变）。
  function search(kind, query, minimumScore) {
    return featureStoreForKind(kind).search(kind, query, minimumScore);
  }

  function learn(input) {
    const kind = input && input.kind;
    return featureStoreForKind(kind).learn(input);
  }

  function learnMany(inputs) {
    const groups = Object.create(null);
    (Array.isArray(inputs) ? inputs : []).forEach(function (input) {
      const feature = featureForKind(input && input.kind);
      (groups[feature] = groups[feature] || []).push(input);
    });
    const total = { count: 0, added: 0, replaced: 0, rejected: 0 };
    Object.keys(groups).forEach(function (feature) {
      const result = getStore(feature).learnMany(groups[feature]);
      total.added += result.added;
      total.replaced += result.replaced;
      total.rejected += result.rejected;
      total.count = result.count;
    });
    return total;
  }

  // 武魂/星魂按 key 在各库都可能存在，getSoul 先查 PK 库再查答题库。
  function getSoul(soulId) {
    return getStore('pk').getSoul(soulId) || getStore('quiz').getSoul(soulId);
  }

  function recentPKMemories(profileKey, limit) {
    return getStore('pk').recentPKMemories(profileKey, limit);
  }

  function findPKProfile(profileKey) {
    return getStore('pk').findPKProfile(profileKey);
  }

  // 汇总状态：避免 soul/star_skill 因导入到多个库而重复计数。
  function status() {
    const q = getStore('quiz').status();
    const p = getStore('pk').status();
    const d = getStore('dungeon').status();
    return {
      count: q.quizCount + q.hideCount + p.pkProfileCount + p.pkMemoryCount + q.soulCount + q.starSkillCount,
      quizCount: q.quizCount,
      hideCount: q.hideCount,
      pkProfileCount: p.pkProfileCount,
      pkMemoryCount: p.pkMemoryCount,
      soulCount: q.soulCount,
      starSkillCount: q.starSkillCount,
      file: path.join(baseDir, FEATURE_FILES.quiz)
    };
  }

  // 把随程序发布的武魂/星魂知识库导入到所有库；返回答题库结果作为主结果。
  function importGameData(sourceFile) {
    const results = importGameDataAll(sourceFile);
    const primary = results.quiz || { imported: false };
    return Object.assign({}, primary, { features: results });
  }

  function importGameDataAll(sourceFile) {
    const results = {};
    // 武魂/星魂数据只灌入需要它的库：答题库（答题/躲猫猫/查询）与 PK 库。
    ['quiz', 'pk'].forEach(function (feature) {
      results[feature] = getStore(feature).importGameData(sourceFile);
    });
    return results;
  }

  return {
    // 统一门面（按 kind 路由）
    search: search,
    learn: learn,
    learnMany: learnMany,
    status: status,
    getSoul: getSoul,
    recentPKMemories: recentPKMemories,
    findPKProfile: findPKProfile,
    importGameData: importGameData,
    importGameDataAll: importGameDataAll,
    // 分库访问
    getStore: getStore,
    quiz: getStore('quiz'),
    pk: getStore('pk'),
    dungeon: getStore('dungeon')
  };
}

module.exports = {
  createLocalKnowledgeStore: createLocalKnowledgeStore,
  _internals: { vectorize: vectorize, cosine: cosine, safeRecord: safeRecord, DIMENSIONS: DIMENSIONS }
};