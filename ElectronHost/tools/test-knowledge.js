'use strict';

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { createLocalKnowledgeStore } = require('../src/local-knowledge');

const root = fs.mkdtempSync(path.join(os.tmpdir(), 'maiyatang-knowledge-test-'));
try {
  const store = createLocalKnowledgeStore(root);
  assert.strictEqual(store.search('quiz', '这道题不存在'), null);

  store.learn({
    kind: 'quiz',
    questionId: 42,
    question: '神将世界中哪种材料可以提升魂力品质？',
    choices: ['魂力灵丹', '铜币', '活力果', '军功'],
    answerIndex: 1
  });
  const quiz = store.search('quiz', '神将世界中哪种材料可以提升魂力品质？\n魂力灵丹\n铜币\n活力果\n军功');
  assert.ok(quiz);
  assert.strictEqual(quiz.source, 'local');
  assert.strictEqual(quiz.answerIndex, 1);
  assert.strictEqual(quiz.answerText, '魂力灵丹');

  store.learn({
    kind: 'hide',
    clue: '找到藏在桃源村附近的红色花朵',
    type: 2,
    info: 12345,
    answerText: 'type=2;info=12345',
    suggestion: '桃源村药店旁边'
  });
  const hide = createLocalKnowledgeStore(root).search('hide', '找到 藏在 桃源村 附近 的 红色花朵');
  assert.ok(hide);
  assert.strictEqual(hide.type, 2);
  assert.strictEqual(hide.info, 12345);
  assert.strictEqual(hide.suggestion, '桃源村药店旁边');
  assert.strictEqual(store.status().quizCount, 1);
  assert.strictEqual(store.status().hideCount, 1);
  assert.throws(function () {
    store.learn({ kind: 'quiz', question: 'invalid', choices: ['a'], answerIndex: 8 });
  });
  assert.ok(fs.existsSync(path.join(root, 'maiyatang-knowledge.json')));
  console.log('[knowledge-test] OK');
} finally {
  fs.rmSync(root, { recursive: true, force: true });
}
