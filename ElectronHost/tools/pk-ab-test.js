'use strict';

// 校场 PK 策略 A/B 对比。
//
//   node tools/pk-ab-test.js --a <策略A.json> --b <策略B.json> [--matches 100] [--seed 42]
//   node tools/pk-ab-test.js --a rule --b <策略.json> [--matches 100] [--seed 42]
//
// 策略文件由 pk_ai/pk_bc.py 或 pk_ai/pk_ppo.py 导出；传 `rule` 表示规则大脑基线。
// 评测在 Python 源码规则模拟器上执行（与训练同环境），输出胜率/场均伤害对比。
const fs = require('fs');
const path = require('path');
const childProcess = require('child_process');
const pkObs = require('../src/pk-obs');
const pkPolicy = require('../src/pk-policy');

function arg(name, fallback) {
  const index = process.argv.indexOf('--' + name);
  return index >= 0 && process.argv[index + 1] ? process.argv[index + 1] : fallback;
}

function pythonBin() {
  return process.env.PYTHON || 'python';
}

// 校验策略文件能在 JS 端加载（维度/版本/动作顺序），避免拿错文件空跑。
function validatePolicy(file, label) {
  if (!file || file === 'rule') return { label: label, file: file, kind: 'rule' };
  if (!fs.existsSync(file)) throw new Error(label + ' 策略文件不存在：' + file);
  const payload = JSON.parse(fs.readFileSync(file, 'utf8'));
  const policy = pkPolicy.createPolicy(payload);
  if (!policy) {
    throw new Error(label + ' 策略无法在 JS 加载（特征/动作/维度不匹配）：' + file
      + ' input=' + payload.input + ' featureVersion=' + payload.featureVersion
      + ' actionVersion=' + payload.actionVersion + ' 期望 input=' + pkObs.FEATURE_SIZE
      + ' featureVersion=' + pkObs.FEATURE_VERSION);
  }
  return { label: label, file: file, kind: policy.kind, threshold: policy.threshold,
    accuracy: payload.metadata && payload.metadata.accuracy, samples: payload.metadata && payload.metadata.samples };
}

function evaluate(file, matches, seed) {
  const args = file === 'rule'
    ? ['-m', 'pk_ai.pk_sim', '--baseline', '--matches', String(matches), '--seed', String(seed)]
    : ['-m', 'pk_ai.pk_sim', '--eval', file, '--matches', String(matches), '--seed', String(seed)];
  const command = [pythonBin(), args];
  const run = childProcess.spawnSync(command[0], command[1], {
    cwd: path.join(__dirname, '..'), encoding: 'utf8', timeout: 600000
  });
  if (run.status !== 0) {
    throw new Error('评测失败（' + file + '）：' + (run.stderr || run.stdout || '').trim());
  }
  const line = (run.stdout || '').trim().split('\n').pop();
  return JSON.parse(line);
}

function main() {
  const a = arg('a');
  const b = arg('b');
  if (!a || !b) throw new Error('用法：node tools/pk-ab-test.js --a <策略A|rule> --b <策略B|rule> [--matches N] [--seed S]');
  const matches = Math.max(1, Number(arg('matches', 100)) || 100);
  const seed = Number(arg('seed', 42)) || 42;
  const infoA = validatePolicy(a, 'A');
  const infoB = validatePolicy(b, 'B');
  const resultA = evaluate(infoA.file, matches, seed);
  const resultB = evaluate(infoB.file, matches, seed);
  const delta = {
    winRate: Math.round((resultB.winRate - resultA.winRate) * 10) / 10,
    wins: resultB.wins - resultA.wins,
    losses: resultB.losses - resultA.losses,
    draws: resultB.draws - resultA.draws
  };
  const report = { matches: matches, seed: seed, a: Object.assign(infoA, { result: resultA }),
    b: Object.assign(infoB, { result: resultB }), delta: delta };
  const json = process.argv.indexOf('--json') >= 0;
  if (json) {
    console.log(JSON.stringify(report, null, 2));
    return;
  }
  const fmtPolicy = function (entry) {
    return (entry.label + ' ' + (entry.kind || 'rule') + (entry.accuracy != null ? ' acc=' + entry.accuracy : ''))
      .padEnd(28);
  };
  console.log('对局 ' + matches + '  种子 ' + seed);
  console.log('A  ' + fmtPolicy(infoA) + '胜 ' + resultA.wins + ' 负 ' + resultA.losses
    + ' 平 ' + resultA.draws + '  胜率 ' + resultA.winRate + '%');
  console.log('B  ' + fmtPolicy(infoB) + '胜 ' + resultB.wins + ' 负 ' + resultB.losses
    + ' 平 ' + resultB.draws + '  胜率 ' + resultB.winRate + '%');
  console.log('Δ胜率 ' + (delta.winRate >= 0 ? '+' : '') + delta.winRate + '%'
    + '  （胜 ' + (delta.wins >= 0 ? '+' : '') + delta.wins
    + ' 负 ' + (delta.losses >= 0 ? '+' : '') + delta.losses + '）');
  if (delta.winRate < -5) {
    console.log('结论：B 明显低于 A，不建议上线。');
    process.exitCode = 1;
  } else if (delta.winRate > 5) {
    console.log('结论：B 明显优于 A，可进入真服 A/B。');
  } else {
    console.log('结论：A/B 差距在噪声范围内（±5%），需增加对局数。');
  }
}

if (require.main === module) {
  try {
    main();
  } catch (error) {
    console.error('[pk-ab-test] ' + (error.message || error));
    process.exit(1);
  }
}

module.exports = { validatePolicy: validatePolicy, evaluate: evaluate };
