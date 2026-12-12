'use strict';

// 实测煮酒答题 AI 链路：是否真的让模型判断选项、每轮响应耗时多少。
// 走的是与游戏完全相同的 dispatchKnowledge -> resolveKnowledge -> callModel 路径，
// 使用一个临时向量库，避免污染真实题库。
//
// 用法：node tools/test-quiz-ai.js [题目数量，默认3]

const fs = require('fs');
const os = require('os');
const path = require('path');
const { createSettingsStore } = require('../src/settings-store');
const bridge = require('../src/game-session-bridge');

const SAMPLES = [
  {
    question: '典故"乐不思蜀"的主角是谁？',
    choices: ['刘备', '刘协', '刘禅', '刘宏'],
    answerIndex: 3
  },
  {
    question: '《西游记》中孙悟空的兵器是什么？',
    choices: ['九齿钉耙', '如意金箍棒', '方天画戟', '青龙偃月刀'],
    answerIndex: 2
  },
  {
    question: '下列哪个不是《三国演义》中的人物？',
    choices: ['曹操', '关羽', '林冲', '诸葛亮'],
    answerIndex: 3
  },
  {
    question: '水的化学式是什么？',
    choices: ['CO2', 'H2O', 'O2', 'NaCl'],
    answerIndex: 2
  },
  {
    question: '《神将世界》中刘备所属势力是？',
    choices: ['魏', '蜀', '吴', '群雄'],
    answerIndex: 2
  }
];

async function main() {
  const count = Math.max(1, Math.min(SAMPLES.length, Number(process.argv[2]) || 3));
  const dataDir = path.join(os.tmpdir(), 'opencode', 'quiz-ai-probe-' + Date.now());
  fs.mkdirSync(dataDir, { recursive: true });

  // 复用登录器真实配置（模型、启用状态），只把向量库指向临时目录。
  const appDataDir = path.join(process.env.APPDATA || os.homedir(), '小熊酱登录器');
  const store = createSettingsStore(appDataDir, null);
  const publicSettings = store.getPublic();
  const settings = Object.assign({}, publicSettings, {
    answerer: Object.assign({}, publicSettings.answerer, { vectorStorePath: dataDir })
  });
  const events = [];
  const options = {
    getSettings: () => settings,
    getModel: () => store.getRuntimeModel(),
    log: (event, fields) => events.push({ event, fields, at: Date.now() })
  };

  if (!settings.answerer || !settings.answerer.aiAssist) {
    console.log('警告：配置中 AI 辅助答题已关闭，本地未命中时会直接返回失败。');
  }
  const runtime = store.getRuntimeModel();
  console.log('模型：', runtime ? `${runtime.name} (${runtime.provider}/${runtime.model}) key=${runtime.apiKey ? '有' : '无'}` : '未配置');
  console.log('向量库(临时)：', dataDir);
  console.log('');

  const durations = [];
  for (let i = 0; i < count; i++) {
    const sample = SAMPLES[i];
    const before = events.length;
    const started = Date.now();
    const result = await bridge.dispatchKnowledge({
      kind: 'quiz',
      action: 'resolve',
      requestId: 'probe-' + Date.now() + '-' + i,
      questionId: 90000 + i,
      question: sample.question,
      choices: sample.choices
    }, options);
    const elapsed = Date.now() - started;
    durations.push(elapsed);
    const phase = events.slice(before).map((e) => e.event);
    const got = result && result.answerIndex;
    const correct = Number(got) === sample.answerIndex;
    console.log(`第${i + 1}题 [${elapsed}ms] 来源=${result && result.source || '-'} ok=${result && result.ok} `
      + `选项=${got || '-'} 预期=${sample.answerIndex} ${correct ? '✓' : (got ? '✗' : '（无答案）')}`);
    console.log(`  理由：${result && result.reason || (result && result.error || '无')}`.slice(0, 200));
    console.log(`  阶段：${phase.join(' -> ')}`);
  }

  const avg = Math.round(durations.reduce((a, b) => a + b, 0) / durations.length);
  console.log('');
  console.log(`平均响应：${avg}ms；最快 ${Math.min(...durations)}ms；最慢 ${Math.max(...durations)}ms`);
  const modelCalls = events.filter((e) => ['model.start', 'model.complete', 'model.http-error', 'model.connection-error', 'knowledge.ai-answer', 'knowledge.ai-error'].includes(e.event));
  console.log('模型调用事件数：', modelCalls.length);
  console.log('模型调用明细：');
  modelCalls.forEach((e) => console.log('  -', e.event, JSON.stringify(e.fields).slice(0, 180)));

  try { fs.rmSync(dataDir, { recursive: true, force: true }); } catch (_) { /* ignore */ }
}

main().catch((error) => { console.error(error); process.exitCode = 1; });
