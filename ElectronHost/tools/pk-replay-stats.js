'use strict';

// 回放统计/校验工具。
//   node tools/pk-replay-stats.js                    汇总所有回放（胜率、伤害、指令及时率、token）
//   node tools/pk-replay-stats.js --since 20261201   只看某天之后
//   node tools/pk-replay-stats.js --json             输出 JSON
//   node tools/pk-replay-stats.js --verify           校验每行结构与动作白名单/掩码
//   node tools/pk-replay-stats.js --match <matchKey> 查看单场元数据与行数
// 目录默认 ElectronHost/data/pk-replay，可用 --dir 或 MYT_PK_REPLAY_DIR 指定。
const fs = require('fs');
const path = require('path');
const { createReplayStore } = require('../src/pk-replay');
const pkMask = require('../src/pk-mask');
const pkObs = require('../src/pk-obs');

function arg(name, fallback) {
  const index = process.argv.indexOf('--' + name);
  return index >= 0 && process.argv[index + 1] ? process.argv[index + 1] : fallback;
}

function rootDir() {
  return path.resolve(arg('dir', process.env.MYT_PK_REPLAY_DIR
    || path.join(__dirname, '..', 'data', 'pk-replay')));
}

function pad(text, width) {
  const value = String(text == null ? '' : text);
  const fill = Math.max(0, width - value.length);
  return value + ' '.repeat(fill);
}

function printSummary(summary) {
  console.log('场次 ' + summary.matches + '（胜 ' + summary.wins + ' / 负 ' + summary.losses
    + ' / 未知 ' + summary.unknown + '）胜率 ' + summary.winRate + '%');
  console.log('平均时长 ' + (summary.durationMs / 1000).toFixed(1) + 's'
    + '  场均输出 ' + summary.dealt + '  场均承伤 ' + summary.taken + '  场均闪避 ' + summary.dodges);
  const c = summary.commands;
  console.log('指挥 发送 ' + c.sent + ' 应用 ' + c.applied + ' 过期 ' + c.stale + ' 失败 ' + c.failed
    + '  及时率 ' + summary.commandTimeliness + '%  过期率 ' + summary.commandStaleRate + '%'
    + '  平均延迟 ' + c.avgMs + 'ms  事件触发 ' + c.eventSends + '  降频 ' + c.modeChanges);
  const tokens = c.promptTokens + c.completionTokens;
  if (tokens) {
    console.log('token 输入 ' + c.promptTokens + '（缓存命中 ' + c.cachedTokens + '）输出 ' + c.completionTokens
      + '  每局约 ' + Math.round(tokens / Math.max(1, summary.matches)));
  }
  const matchups = Object.keys(summary.byMatchup || {});
  if (matchups.length) {
    console.log('');
    console.log(pad('对位', 18) + pad('场次', 6) + pad('胜', 4) + pad('负', 4) + '胜率');
    matchups.sort(function (a, b) { return summary.byMatchup[b].matches - summary.byMatchup[a].matches; })
      .forEach(function (key) {
        const row = summary.byMatchup[key];
        console.log(pad(key, 18) + pad(row.matches, 6) + pad(row.wins, 4) + pad(row.losses, 4)
          + (row.matches ? Math.round(row.wins / row.matches * 1000) / 10 : 0) + '%');
      });
  }
}

// 校验一行：紧凑观测版本、动作白名单、掩码。返回问题描述列表。
function verifyRow(row, index) {
  const problems = [];
  if (!row || typeof row !== 'object') return ['第 ' + index + ' 行不是对象'];
  if (!pkObs.isCompact(row.o)) problems.push('第 ' + index + ' 行观测版本不正确');
  const action = row.a;
  if (!Array.isArray(action) || action.length !== 4) {
    problems.push('第 ' + index + ' 行动作格式不正确');
    return problems;
  }
  const normalized = { moveX: Number(action[0]) || 0, moveY: Number(action[1]) || 0,
    attack: String(action[2] || 'wait'), skillSlot: Number(action[3]) || 0 };
  if (!pkMask.allowed(pkMask.mask(row.o), normalized)) {
    problems.push('第 ' + index + ' 行动作越权：' + JSON.stringify(action)
      + '（' + pkMask.rejectReason(pkMask.mask(row.o), normalized) + '）');
  }
  return problems;
}

async function verifyAll(store) {
  const rows = await store.list();
  const report = { matches: 0, rows: 0, problems: [] };
  for (const item of rows) {
    const file = path.join(store.root, item.day, String(item.matchKey).replace(/[^0-9A-Za-z_-]+/g, '_').slice(0, 80) + '.jsonl');
    let match;
    try { match = await store.readMatch(file); } catch (error) { report.problems.push(item.matchKey + ': ' + error.message); continue; }
    report.matches++;
    report.rows += match.rows.length;
    match.rows.forEach(function (row, index) {
      verifyRow(row, index).forEach(function (problem) { report.problems.push(item.matchKey + ' ' + problem); });
    });
  }
  return report;
}

async function main() {
  const store = createReplayStore({ root: rootDir() });
  if (process.argv.indexOf('--match') >= 0) {
    const key = arg('match');
    const index = (await store.list()).find(function (row) { return row.matchKey === key; });
    if (!index) throw new Error('未找到场次 ' + key);
    const file = path.join(store.root, index.day, String(key).replace(/[^0-9A-Za-z_-]+/g, '_').slice(0, 80) + '.jsonl');
    const match = await store.readMatch(file);
    const output = { index: index, meta: match.meta, rows: match.rows.length,
      bytes: fs.statSync(file).size, first: match.rows[0], last: match.rows[match.rows.length - 1] };
    if (process.argv.indexOf('--json') >= 0) console.log(JSON.stringify(output, null, 2));
    else {
      console.log('场次 ' + key + '  行数 ' + output.rows + '  体积 ' + Math.round(output.bytes / 1024) + 'KB');
      console.log('元数据 ' + JSON.stringify(match.meta));
      console.log('首行 ' + JSON.stringify(match.rows[0]));
      console.log('末行 ' + JSON.stringify(match.rows[match.rows.length - 1]));
    }
    return;
  }
  if (process.argv.indexOf('--verify') >= 0) {
    const report = await verifyAll(store);
    console.log(JSON.stringify(report, null, 2));
    if (report.problems.length) process.exitCode = 1;
    return;
  }
  const summary = await store.stats(arg('since'));
  if (process.argv.indexOf('--json') >= 0) console.log(JSON.stringify(summary, null, 2));
  else printSummary(summary);
}

if (require.main === module) {
  main().catch(function (error) { console.error('[pk-replay-stats] ' + (error.message || error)); process.exit(1); });
}

module.exports = { verifyRow: verifyRow, verifyAll: verifyAll, printSummary: printSummary };
