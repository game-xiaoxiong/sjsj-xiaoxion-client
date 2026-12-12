'use strict';

// 把武魂/星魂知识库合并进向量库（只 upsert soul/star_skill，不动答题和 PK 经验）。
//   node tools/import-knowledge.js [源文件] [向量库目录]
// 默认：ElectronHost/maiyatang-knowledge.json → ElectronHost/data/vector-db
// 程序启动时也会自动对设置里的向量库目录做同样的导入（同一版本只导入一次）。
const path = require('path');
const { createLocalKnowledgeStore } = require('../src/local-knowledge');

const source = path.resolve(process.argv[2] || path.join(__dirname, '..', 'maiyatang-knowledge.json'));
const target = path.resolve(process.argv[3] || path.join(__dirname, '..', 'data', 'vector-db'));
if (path.join(target, 'maiyatang-knowledge.json') === source) {
  console.error('源文件和目标向量库是同一个文件');
  process.exit(1);
}
const store = createLocalKnowledgeStore(target);
const before = store.status();
const result = store.importGameData(source);
if (result.error) { console.error('[import-knowledge] ' + result.error); process.exit(1); }
const after = store.status();
console.log('[import-knowledge] ' + source + ' -> ' + after.file);
console.log('  ' + (result.upToDate ? '已是最新，未改动' : '新增 ' + result.added + ' 条，更新 ' + result.replaced + ' 条，拒绝 ' + result.rejected + ' 条'));
console.log('  武魂 ' + before.soulCount + ' -> ' + after.soulCount + '，星魂技能 ' + before.starSkillCount + ' -> ' + after.starSkillCount
  + '，答题 ' + before.quizCount + ' -> ' + after.quizCount + '，总计 ' + after.count);
