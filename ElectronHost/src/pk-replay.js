'use strict';

// 校场 PK 回放存储（主进程）。
//
// 目录结构：
//   <root>/index.jsonl                 每场一行摘要（胜率/费用/指令指标都从这里统计）
//   <root>/<YYYYMMDD>/<matchKey>.jsonl  每次决策一行：{t, o:紧凑观测, a:动作, s:来源, i:意图}
//   <root>/<YYYYMMDD>/<matchKey>.meta.json 场次元数据（双方武魂、方案、统计、配置快照）
//
// 只记录游戏状态与动作，不记录账号、密码、Cookie、聊天内容。
const fs = require('fs');
const path = require('path');

const FILE_LIMIT = 24 * 1024 * 1024;      // 单文件安全上限
const ROW_LIMIT = 4096;                    // 单次追加行数上限
const INDEX_LIMIT = 8 * 1024 * 1024;
const DEFAULT_RETENTION_DAYS = 30;
const DEFAULT_MAX_BYTES = 500 * 1024 * 1024;

function dayOf(date) {
  const d = date instanceof Date ? date : new Date(date || Date.now());
  const p = function (n) { return String(n).padStart(2, '0'); };
  return '' + d.getFullYear() + p(d.getMonth() + 1) + p(d.getDate());
}

function safeName(value) {
  return String(value || '').replace(/[^0-9A-Za-z_-]+/g, '_').slice(0, 80) || 'match';
}

function num(value, fallback) {
  const n = Number(value);
  return Number.isFinite(n) ? n : fallback;
}

function clip(value, max) {
  return String(value == null ? '' : value).slice(0, max);
}

// 元数据白名单：避免把任意对象/敏感字段写进回放。
function sanitizeMeta(input) {
  input = input && typeof input === 'object' ? input : {};
  const stats = input.stats && typeof input.stats === 'object' ? input.stats : {};
  const commands = stats.commands && typeof stats.commands === 'object' ? stats.commands : {};
  return {
    v: 1,
    matchKey: clip(input.matchKey, 80),
    day: clip(input.day, 8),
    startedAt: num(input.startedAt, 0),
    endedAt: num(input.endedAt, 0),
    durationMs: num(input.durationMs, 0),
    outcome: ['win', 'loss', 'unknown'].indexOf(String(input.outcome)) >= 0 ? String(input.outcome) : 'unknown',
    souls: {
      me: clip(input.souls && input.souls.me, 20),
      enemy: clip(input.souls && input.souls.enemy, 20)
    },
    levels: { me: num(input.levels && input.levels.me, 0), enemy: num(input.levels && input.levels.enemy, 0) },
    profileKey: clip(input.profileKey, 180),
    planSource: clip(input.planSource, 20),
    style: clip(input.style, 20),
    plan: input.plan && typeof input.plan === 'object' ? input.plan : null,
    config: input.config && typeof input.config === 'object' ? input.config : null,
    rows: num(input.rows, 0),
    stats: {
      dealt: num(stats.dealt, 0), taken: num(stats.taken, 0), dodges: num(stats.dodges, 0),
      hpRatio: num(stats.hpRatio, 0), enemyHpRatio: num(stats.enemyHpRatio, 0),
      intentsApplied: num(stats.intentsApplied, 0),
      skillUse: stats.skillUse && typeof stats.skillUse === 'object' ? stats.skillUse : {},
      dealtBy: Array.isArray(stats.dealtBy) ? stats.dealtBy.slice(0, 5) : [],
      takenBy: Array.isArray(stats.takenBy) ? stats.takenBy.slice(0, 5) : [],
      commands: {
        sent: num(commands.sent, 0), applied: num(commands.applied, 0), stale: num(commands.stale, 0),
        failed: num(commands.failed, 0), avgMs: num(commands.avgMs, 0),
        promptTokens: num(commands.promptTokens, 0), completionTokens: num(commands.completionTokens, 0),
        cachedTokens: num(commands.cachedTokens, 0),
        eventSends: num(commands.eventSends, 0), modeChanges: num(commands.modeChanges, 0)
      }
    }
  };
}

function createReplayStore(options) {
  options = options || {};
  const root = path.resolve(String(options.root || ''));
  const retentionDays = Math.max(1, Math.min(365, num(options.retentionDays, DEFAULT_RETENTION_DAYS)));
  const maxBytes = Math.max(1024 * 1024, num(options.maxBytes, DEFAULT_MAX_BYTES));
  const log = typeof options.log === 'function' ? options.log : function () {};
  const chains = Object.create(null);
  let indexBytes = null;

  function fileFor(matchKey, day) {
    return path.join(root, day || dayOf(), safeName(matchKey) + '.jsonl');
  }

  function metaFor(matchKey, day) {
    return path.join(root, day || dayOf(), safeName(matchKey) + '.meta.json');
  }

  function enqueue(key, task) {
    const previous = chains[key] || Promise.resolve();
    const next = previous.then(task, task);
    chains[key] = next.catch(function () { /* 队列自身不保留失败 */ });
    return next;
  }

  async function ensureRoot() {
    await fs.promises.mkdir(root, { recursive: true });
  }

  // 追加一批决策行。逐行 JSON.stringify；超长行丢弃并计数。
  async function append(matchKey, rows) {
    if (!Array.isArray(rows) || !rows.length) return { ok: true, written: 0, dropped: 0 };
    const list = rows.slice(0, ROW_LIMIT);
    const lines = [];
    let dropped = Math.max(0, rows.length - ROW_LIMIT);
    for (const row of list) {
      let line;
      try { line = JSON.stringify(row); } catch (_) { dropped++; continue; }
      if (!line || line.length > 16 * 1024) { dropped++; continue; }
      lines.push(line + '\n');
    }
    const file = fileFor(matchKey);
    if (!lines.length) return { ok: true, written: 0, dropped: dropped };
    return enqueue('append:' + file, async function () {
      await ensureRoot();
      await fs.promises.mkdir(path.dirname(file), { recursive: true });
      try {
        const stat = await fs.promises.stat(file).catch(function () { return null; });
        if (stat && stat.size > FILE_LIMIT) {
          return { ok: false, written: 0, dropped: dropped, error: 'replay file too large' };
        }
      } catch (_) { /* 不存在则新建 */ }
      await fs.promises.appendFile(file, lines.join(''), { encoding: 'utf8', mode: 0o600 });
      return { ok: true, written: lines.length, dropped: dropped };
    });
  }

  // 写入场次元数据：<matchKey>.meta.json + index.jsonl 一行摘要。
  async function finish(input) {
    const meta = sanitizeMeta(input);
    if (!meta.matchKey) return { ok: false, error: 'matchKey required' };
    const day = meta.day || dayOf(meta.endedAt || Date.now());
    meta.day = day;
    const file = metaFor(meta.matchKey, day);
    const indexLine = {
      matchKey: meta.matchKey, day: day, endedAt: meta.endedAt, outcome: meta.outcome,
      souls: meta.souls, levels: meta.levels, profileKey: meta.profileKey,
      planSource: meta.planSource, style: meta.style, rows: meta.rows,
      dealt: meta.stats.dealt, taken: meta.stats.taken, dodges: meta.stats.dodges,
      commands: meta.stats.commands
    };
    return enqueue('finish:' + meta.matchKey, async function () {
      await ensureRoot();
      await fs.promises.mkdir(path.dirname(file), { recursive: true });
      await fs.promises.writeFile(file, JSON.stringify(meta, null, 2), { encoding: 'utf8', mode: 0o600 });
      const index = path.join(root, 'index.jsonl');
      if (indexBytes == null) {
        const stat = await fs.promises.stat(index).catch(function () { return null; });
        indexBytes = stat ? stat.size : 0;
      }
      if (indexBytes > INDEX_LIMIT) {
        // 索引过大时轮转，保留最近的记录由下次重建，避免无限增长。
        await fs.promises.rename(index, index + '.old').catch(function () { });
        indexBytes = 0;
      }
      const line = JSON.stringify(indexLine) + '\n';
      await fs.promises.appendFile(index, line, { encoding: 'utf8', mode: 0o600 });
      indexBytes += Buffer.byteLength(line, 'utf8');
      return { ok: true, file: file, matchKey: meta.matchKey };
    });
  }

  async function readIndex() {
    const file = path.join(root, 'index.jsonl');
    const text = await fs.promises.readFile(file, 'utf8').catch(function () { return ''; });
    const rows = [];
    text.split('\n').forEach(function (line) {
      const value = line.trim();
      if (!value) return;
      try { rows.push(JSON.parse(value)); } catch (_) { /* 跳过损坏行 */ }
    });
    return rows;
  }

  async function list(sinceDay) {
    const rows = await readIndex();
    const since = String(sinceDay || '').replace(/[^0-9]/g, '');
    return rows.filter(function (r) { return !since || String(r.day || '') >= since; });
  }

  async function stats(sinceDay) {
    const rows = await list(sinceDay);
    const summary = {
      matches: rows.length, wins: 0, losses: 0, unknown: 0, winRate: 0,
      durationMs: 0, dealt: 0, taken: 0, dodges: 0,
      commands: { sent: 0, applied: 0, stale: 0, failed: 0, eventSends: 0, modeChanges: 0,
        promptTokens: 0, completionTokens: 0, cachedTokens: 0, avgMs: 0 },
      byMatchup: {}
    };
    let durationSum = 0, msWeighted = 0, msCount = 0;
    rows.forEach(function (r) {
      const outcome = String(r.outcome || 'unknown');
      if (outcome === 'win') summary.wins++;
      else if (outcome === 'loss') summary.losses++;
      else summary.unknown++;
      summary.dealt += num(r.dealt, 0);
      summary.taken += num(r.taken, 0);
      summary.dodges += num(r.dodges, 0);
      durationSum += num(r.durationMs, 0);
      const c = r.commands || {};
      Object.keys(summary.commands).forEach(function (k) {
        if (k === 'avgMs') return;
        summary.commands[k] += num(c[k], 0);
      });
      if (num(c.avgMs, 0) > 0 && num(c.applied, 0) > 0) {
        msWeighted += num(c.avgMs, 0) * num(c.applied, 0);
        msCount += num(c.applied, 0);
      }
      const me = r.souls && r.souls.me || '?';
      const enemy = r.souls && r.souls.enemy || '?';
      const key = me + ' vs ' + enemy;
      const bucket = summary.byMatchup[key] || (summary.byMatchup[key] = { matches: 0, wins: 0, losses: 0 });
      bucket.matches++;
      if (outcome === 'win') bucket.wins++;
      else if (outcome === 'loss') bucket.losses++;
    });
    summary.durationMs = rows.length ? Math.round(durationSum / rows.length) : 0;
    summary.winRate = summary.matches ? Math.round(summary.wins / summary.matches * 1000) / 10 : 0;
    summary.commands.avgMs = msCount ? Math.round(msWeighted / msCount) : 0;
    summary.dealt = Math.round(summary.dealt);
    summary.taken = Math.round(summary.taken);
    summary.commandTimeliness = summary.commands.sent
      ? Math.round(summary.commands.applied / summary.commands.sent * 1000) / 10 : 0;
    summary.commandStaleRate = summary.commands.sent
      ? Math.round(summary.commands.stale / summary.commands.sent * 1000) / 10 : 0;
    return summary;
  }

  // 读取单场回放：{rows, meta}。行格式：{t, o, a, s, i}。
  async function readMatch(file) {
    const target = path.resolve(String(file || ''));
    if (target !== root && !target.startsWith(root + path.sep)) {
      throw new Error('回放文件不在回放目录内');
    }
    const text = await fs.promises.readFile(target, 'utf8');
    const rows = [];
    text.split('\n').forEach(function (line) {
      const value = line.trim();
      if (!value) return;
      try { rows.push(JSON.parse(value)); } catch (_) { /* 跳过 */ }
    });
    const meta = await fs.promises.readFile(target.replace(/\.jsonl$/, '.meta.json'), 'utf8')
      .then(function (raw) { return JSON.parse(raw); }, function () { return null; });
    return { rows: rows, meta: meta };
  }

  async function dirSize(dir) {
    const entries = await fs.promises.readdir(dir, { withFileTypes: true }).catch(function () { return []; });
    let total = 0;
    for (const entry of entries) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) total += await dirSize(full);
      else {
        const stat = await fs.promises.stat(full).catch(function () { return null; });
        if (stat) total += stat.size;
      }
    }
    return total;
  }

  // 清理：先按天数删，再按总量从最旧开始删；index 不删。
  async function prune(now) {
    const cutoff = dayOf((now || Date.now()) - retentionDays * 86400000);
    const dirs = (await fs.promises.readdir(root, { withFileTypes: true }).catch(function () { return []; }))
      .filter(function (e) { return e.isDirectory() && /^\d{8}$/.test(e.name); })
      .map(function (e) { return e.name; })
      .sort();
    const removed = [];
    for (const day of dirs) {
      if (day < cutoff) {
        await fs.promises.rm(path.join(root, day), { recursive: true, force: true });
        removed.push(day);
      }
    }
    let remaining = dirs.filter(function (d) { return removed.indexOf(d) < 0; });
    let total = await dirSize(root);
    while (total > maxBytes && remaining.length) {
      const day = remaining.shift();
      await fs.promises.rm(path.join(root, day), { recursive: true, force: true });
      removed.push(day);
      total = await dirSize(root);
    }
    if (removed.length) log('[PK回放] 已清理 ' + removed.join(','));
    return { removed: removed };
  }

  async function status() {
    return { root: root, retentionDays: retentionDays, maxBytes: maxBytes, bytes: await dirSize(root) };
  }

  return { root: root, append: append, finish: finish, list: list, stats: stats,
    readMatch: readMatch, prune: prune, status: status, _sanitizeMeta: sanitizeMeta };
}

module.exports = { createReplayStore: createReplayStore, dayOf: dayOf, safeName: safeName };
