'use strict';

// 用登录器当前启用的真实模型实测 PK 实时指挥：延迟、JSON 合格率、token 用量。
// 会真实调用模型并产生费用（每次约 500~700 输入 token、≤80 输出 token）。
//
// 用法：node tools/probe-pk-command.js [次数，默认 10] [间隔毫秒，默认 500]
// 按每秒 2 次的节奏发，同时最多 1 个在途，与游戏内行为一致。

const os = require('os');
const path = require('path');
const { createSettingsStore } = require('../src/settings-store');
const bridge = require('../src/game-session-bridge');
const pkBrain = require('../src/pk-brain');

const STATES = [
  't=3.2s 敌相对我 dx=180 dy=6 J距45 KJ距120\n我 血100% 蓝90%\n敌 血100%\n可用技能:1致残(250) 2义剑(290) 3驭剑(r260)\n近况:无\n当前意图:无 动作:approach 累计输出0 承伤0',
  't=8.7s 敌相对我 dx=95 dy=-4 J距45 KJ距120\n我 血71% 蓝62%\n敌 血88% 正放:千里单骑(范围320)\n可用技能:2义剑(290)\n近况:敌起手千里单骑(0.2s前);我被千里单骑打掉18%(0.1s前)\n当前意图:压上 剩0.6s 动作:dodge 累计输出1200 承伤6900',
  't=21.4s 敌相对我 dx=40 dy=0 J距45 KJ距120\n我 血45% 蓝30%\n敌 血22% 硬直\n可用技能:1致残(250) 3驭剑(r260)\n近况:我闪避(1.2s前)\n当前意图:风筝 剩1.1s 动作:punish 累计输出20100 承伤13200'
];

async function main() {
  const count = Math.max(1, Math.min(60, Number(process.argv[2]) || 10));
  const interval = Math.max(100, Number(process.argv[3]) || 500);
  const appDataDir = path.join(process.env.APPDATA || os.homedir(), '小熊酱登录器');
  const store = createSettingsStore(appDataDir, null);
  const runtime = store.getRuntimeModel();
  if (!runtime) throw new Error('登录器里没有启用的模型');
  console.log('模型：' + runtime.name + ' (' + runtime.provider + '/' + runtime.model + ')');
  const settings = Object.assign({}, store.getPublic(), {
    answerer: { aiAssist: true, vectorStorePath: path.join(os.tmpdir(), 'opencode', 'pk-command-probe') }
  });
  const plan = pkBrain.normalizePlan({ style: 'counter', preferredRange: 160, notes: '关羽突进霸体，站在突进距离外等他出手',
    threats: [{ name: '千里单骑', reaction: 'dodge' }, { name: '威震华夏', reaction: 'dodge' }] }, null);
  const options = { getSettings: () => settings, getModel: () => store.getRuntimeModel(), log: () => {} };
  const rows = [];
  let nextAt = Date.now();
  for (let i = 0; i < count; i++) {
    const wait = nextAt - Date.now();
    if (wait > 0) await new Promise(r => setTimeout(r, wait));
    nextAt = Date.now() + interval;
    const started = Date.now();
    const result = await bridge.dispatchKnowledge({ kind: 'pk', action: 'command', requestId: 'probe-' + i,
      matchup: '刘备 vs 关羽', slotsText: '1致残(CD8s) 2义剑(CD3s) 3驭剑(CD3s)', plan: plan,
      stateText: STATES[i % STATES.length] }, options);
    const usage = result.usage || {};
    const row = { i: i, ok: !!result.ok, ms: Date.now() - started,
      prompt: Number(usage.prompt_tokens) || 0, completion: Number(usage.completion_tokens) || 0,
      cached: Number(usage.prompt_cache_hit_tokens || (usage.prompt_tokens_details && usage.prompt_tokens_details.cached_tokens)) || 0,
      intent: result.intent ? result.intent.mode + ' ' + result.intent.why : String(result.error || '') };
    rows.push(row);
    console.log(JSON.stringify(row));
  }
  const ok = rows.filter(r => r.ok);
  const ms = ok.map(r => r.ms).sort((a, b) => a - b);
  const sum = k => ok.reduce((n, r) => n + r[k], 0);
  console.log('\n合格 ' + ok.length + '/' + rows.length
    + (ms.length ? '，延迟 最快' + ms[0] + 'ms 中位' + ms[Math.floor(ms.length / 2)] + 'ms 最慢' + ms[ms.length - 1] + 'ms' : '')
    + (ok.length ? '，平均输入 ' + Math.round(sum('prompt') / ok.length) + '（缓存命中 ' + Math.round(sum('cached') / ok.length)
      + '）输出 ' + Math.round(sum('completion') / ok.length) + ' token' : ''));
  const late = rows.filter(r => r.ok && r.ms > 3000).length;
  console.log('超过 3 秒的回答在游戏里会被丢弃：' + late + ' 次；其余回答的有效期会扣掉各自的延迟。');
}

// keep-alive 连接池会保持进程不退出，跑完显式结束。
main().then(() => process.exit(0), error => { console.error(error); process.exit(1); });
