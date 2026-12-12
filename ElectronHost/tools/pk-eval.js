'use strict';

// 校场 PK 评测工具（M1：回放统计 + 动作合规/分布评测）。
//
//   node tools/pk-eval.js stats [--dir <回放目录>] [--since YYYYMMDD] [--json]
//   node tools/pk-eval.js policy --file <某场回放.jsonl> [--json]
//
// policy 模式不依赖游戏：逐行用同一套掩码判定回放动作是否合法，统计动作分布、
// 意图覆盖、观测体积与越权原因。胜负对比需要动力学模拟（P1），M1 只用回放统计。
const fs = require('fs');
const path = require('path');
const { createReplayStore } = require('../src/pk-replay');
const pkMask = require('../src/pk-mask');
const pkObs = require('../src/pk-obs');
const { verifyRow, printSummary } = require('./pk-replay-stats');

function arg(name, fallback) {
  const index = process.argv.indexOf('--' + name);
  return index >= 0 && process.argv[index + 1] ? process.argv[index + 1] : fallback;
}

function evaluateRows(rows) {
  const report = {
    rows: rows.length, obsBytes: 0, allowed: 0, violations: 0, reasons: {},
    attacks: { wait: 0, j: 0, kj: 0, skill: 0 }, skills: {}, intents: {},
    maskAvailable: { j: 0, kj: 0, move: 0, skill: 0 }
  };
  rows.forEach(function (row, index) {
    const problems = verifyRow(row, index);
    if (problems.length) {
      report.violations++;
      const action = Array.isArray(row.a) ? row.a : [];
      const normalized = { moveX: Number(action[0]) || 0, moveY: Number(action[1]) || 0,
        attack: String(action[2] || 'wait'), skillSlot: Number(action[3]) || 0 };
      const reason = pkMask.rejectReason(pkMask.mask(row.o), normalized) || 'invalid';
      report.reasons[reason] = (report.reasons[reason] || 0) + 1;
    } else {
      report.allowed++;
    }
    if (row.o) report.obsBytes += Buffer.byteLength(JSON.stringify(row.o));
    const action = Array.isArray(row.a) ? row.a : [];
    const attack = String(action[2] || 'wait');
    if (Object.prototype.hasOwnProperty.call(report.attacks, attack)) report.attacks[attack]++;
    if (attack === 'skill') report.skills[String(action[3])] = (report.skills[String(action[3])] || 0) + 1;
    if (row.i) report.intents[row.i] = (report.intents[row.i] || 0) + 1;
    const mask = pkMask.mask(row.o);
    if (mask.j) report.maskAvailable.j++;
    if (mask.kj) report.maskAvailable.kj++;
    if (mask.mv.left || mask.mv.right || mask.mv.up || mask.mv.down) report.maskAvailable.move++;
    if (Object.keys(mask.sk).some(function (slot) { return mask.sk[slot]; })) report.maskAvailable.skill++;
  });
  report.avgObsBytes = rows.length ? Math.round(report.obsBytes / rows.length) : 0;
  report.allowedRate = rows.length ? Math.round(report.allowed / rows.length * 1000) / 10 : 0;
  return report;
}

async function main() {
  const mode = process.argv[2] || 'stats';
  if (mode === 'stats') {
    const root = path.resolve(arg('dir', process.env.MYT_PK_REPLAY_DIR
      || path.join(__dirname, '..', 'data', 'pk-replay')));
    const summary = await createReplayStore({ root: root }).stats(arg('since'));
    if (process.argv.indexOf('--json') >= 0) console.log(JSON.stringify(summary, null, 2));
    else printSummary(summary);
    return;
  }
  if (mode === 'policy') {
    const file = arg('file');
    if (!file) throw new Error('需要 --file <回放.jsonl>');
    const text = fs.readFileSync(path.resolve(file), 'utf8');
    const rows = [];
    text.split('\n').forEach(function (line) {
      const value = line.trim();
      if (value) { try { rows.push(JSON.parse(value)); } catch (_) { /* 跳过坏行 */ } }
    });
    const report = evaluateRows(rows);
    if (process.argv.indexOf('--json') >= 0) console.log(JSON.stringify(report, null, 2));
    else {
      console.log('行数 ' + report.rows + '  动作合规率 ' + report.allowedRate + '%  越权 ' + report.violations);
      console.log('观测平均 ' + report.avgObsBytes + 'B');
      console.log('动作 ' + JSON.stringify(report.attacks) + '  技能槽 ' + JSON.stringify(report.skills));
      console.log('意图覆盖 ' + JSON.stringify(report.intents));
      if (report.violations) console.log('越权原因 ' + JSON.stringify(report.reasons));
    }
    if (report.violations) process.exitCode = 1;
    return;
  }
  throw new Error('未知模式：' + mode + '（stats|policy）');
}

if (require.main === module) {
  main().catch(function (error) { console.error('[pk-eval] ' + (error.message || error)); process.exit(1); });
}

module.exports = { evaluateRows: evaluateRows };
