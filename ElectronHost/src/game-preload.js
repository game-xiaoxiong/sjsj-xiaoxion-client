'use strict';

// Game-window preload (Electron 11 has no webContents.mainFrame API, so probes
// are driven from inside each frame via preload + nodeIntegrationInSubFrames).
//
// contextIsolation is OFF for game windows (same trust model as the Swift build,
// which injected scripts into the page): the SWF exports like GetLogoutTip() are
// expandos that only exist in the page's own world.
//
// Frames:
//   - wrapper frame (data:)      → top-level probe + 底部功能菜单（sheet 页）
//   - game.html iframe frame     → page-state probes + 直接调用 SWF 的 ExternalInterface

const { ipcRenderer } = require('electron');
const probes = require('./probes');
const flashJson = require('./flash-json');
const { createPKAgentBridge } = require('./pk-agent-bridge');

function send(tag, json) {
  try {
    ipcRenderer.send('game-probe', { tag: tag, json: String(json).slice(0, 4000) });
  } catch (e) { /* ignore */ }
}

function evalJS(js) {
  try {
    // eslint-disable-next-line no-eval
    const r = eval(js);
    return typeof r === 'string' ? r : JSON.stringify(r);
  } catch (e) {
    return JSON.stringify({ evalErr: String(e) });
  }
}

const loc = String(location.href || '');
const timers = [];
let mainControllerConnected = false;
let lastMainAgentStatus = '';
let lastPKAIStatus = '';
let lastMenuState = {};
const isMytGameFrame = /^(sjsj-client\.wanwan4399\.com|sjsj\.4399\.com)$/i
  .test(String(location.hostname || ''));

function later(ms, fn) { timers.push(setTimeout(fn, ms)); }

// ---------------------------------------------------------------------------
// 窗口底部功能菜单（sheet 页）
// 点击按钮 → IPC → 主进程 → game.html frame → SWF 的 mytCommand(cmd)。
// 不再模拟按键，因此不依赖 Flash 插件的键盘焦点；按钮文案/高亮由 SWF 的
// mytState() 定时刷新（启动后显示"停止 X"，未启动显示"启动 X"）。
// ---------------------------------------------------------------------------

// 一级 sheet + 刷材料/PK 下的子 sheet
const SHEETS = [
  {
    id: 'basic', label: '基础'
    // 自定义控件面板，见 basicPanelHtml()：左侧出战武魂属性 + 普工连击/帧率60 勾选
  },
  {
    id: 'farm', label: '刷材料',
    subs: [
      { id: 'daily', label: '日常' },   // 自定义控件面板，见 dailyPanelHtml()
      { id: 'star', label: '星魂' },   // 自定义控件面板，见 starPanelHtml()
      { id: 'tm', label: '天命兽' },   // 自定义控件面板，见 tmPanelHtml()
      { id: 'lotus', label: '轮回莲台' },
      { id: 'campaign', label: '城池', items: ['campaign'] },
      { id: 'capture', label: '魂器捕捉' }   // 自定义控件面板，见 catchPanelHtml()
    ]
  },
  {
    id: 'pk', label: 'PK',
    subs: [
      { id: 'arena', label: '校场PK' },
      { id: 'test', label: '测试PK' }
    ]
  },
  {
    id: 'other', label: '其他',
    subs: [
      { id: 'current', label: '现时活动' },   // 自定义控件面板，见 currentPanelHtml()
      { id: 'tests', label: '其他功能', items: ['bonfire_test', 'catchcat_test', 'soul_upgrade'] }
    ]
  }
];

// 按钮定义：label=未启动文案；onText=启动后文案；state=对应 mytState() 的键。
// 基础页(普工连击/帧率60)与魂器捕捉已是自定义面板，不走通用按钮；只保留通用 `.mbtn`。
const BTN = {
  daily:      { label: '刷日常',  state: 'daily' },
  campaign:   { label: '城池征战', state: 'campaign' },
  pk:         { label: '校场PK',  state: 'pk' },
  bonfire_test: { label: '煮酒答题', onText: '停止煮酒答题', state: 'bonfiretest' },
  catchcat_test: { label: '躲猫猫', onText: '停止躲猫猫', state: 'catchcattest' },
  soul_upgrade: { label: '一键升级出战武魂', onText: '停止升级', state: 'soulupgrade' }
};

function btnHtml(cmd) {
  const b = BTN[cmd] || { label: cmd };
  return '<button type="button" class="mbtn" data-cmd="' + cmd + '">' + b.label + '</button>';
}

// 日常子页（2026-11-29 重做）：副本多选 + 功能勾选 + 一键日常。
// 副本列表由 SWF 经 mytState 的 dailydungeons 键推送（id|名称~…）动态填充。
// 日常可刷副本（ID + 中文名）。源码中名称多来自运行时配置，这里按 DailyDungeonPlan
// 的 PASSES / LAST_PASSES 固定下来；选中项通过 opts 传给 SWF 做 jobs() 过滤。
// 日常副本分组：平铺只显示分组（主勾选），"更多"浮层里是组内具体副本（细勾选）。
// items 里的 value 直接就是传给 SWF 的 token（activity = 动态活动渠道副本）。
const DAILY_GROUPS = [
  { name: '神君营副本', items: [['122902', '动动停'], ['217942', '极速大作战'], ['217922', '勇斗树妖']] },
  { name: '日常副本', items: [['700003', '兵贵神速'], ['710003', '秣马厉兵'], ['730002', '剑冢'],
    ['181082', '灵武秘境'], ['280032', '堕落树妖（简单）'], ['280041', '持戒修身']] },
  { name: '天命兽3副本', items: [['290092', '天命神鹿'], ['290042', '天命鲮龙'], ['290142', '天命巨蟒']] },
  { name: '活动副本', items: [['activity', '活动渠道副本']] }
];

const DAILY_FEATS = [
  ['gift', '城池赠心'], ['1', '魂力品质'], ['2', '技能灵炼'], ['3', '煮酒答题'],
  ['4', '研习心法'], ['5', '卧龙塔'], ['6', '过关斩将'], ['7', '躲猫猫'], ['8', '领日常奖']
];

function dailyPanelHtml() {
  // 默认全部勾选；取消勾选的项目不执行，没有"全不选=全部"的逻辑。
  // 平铺：左栏副本分组、右栏前 5 个功能；其余收进各自的「更多」浮层。
  const masters = DAILY_GROUPS.map(function (g, i) {
    return '<label class="tmchk"><input type="checkbox" data-group="' + i + '" checked />' + g.name + '</label>';
  }).join('');
  const flatFeats = DAILY_FEATS.slice(0, 5).map(function (f) {
    return '<label class="tmchk"><input type="checkbox" value="' + f[0] + '" data-feat="' + f[0] + '" checked />' + f[1] + '</label>';
  }).join('');
  return '<div class="dailywrap">'
    + '<div class="dailypanes">'
    + '<div class="dailycol">'
    + '<div class="dailyflat" id="dailydgflat"><span class="tmhint">副本</span>' + masters + '</div>'
    + '<button type="button" class="dropbtn" data-drop="dung">更多▾</button>'
    + '</div>'
    + '<div class="dailycol">'
    + '<div class="dailyflat" id="dailyfeatflat"><span class="tmhint">功能</span>' + flatFeats + '</div>'
    + '<button type="button" class="dropbtn" data-drop="feat">更多▾</button>'
    + '</div>'
    + '</div>'
    + '<div class="dailybar"><div id="dailylog" class="tmlog">未运行</div>'
    + '<button type="button" class="tmbtn" id="dailystart">一键日常</button></div>'
    + '</div>';
}

// 「更多」浮层：fixed 定位，弹在菜单条上方（不占面板高度，也不会被 overflow:hidden 裁掉）。
let __mytDrop = null;

function hideDailyDrop() {
  if (!__mytDrop) return;
  __mytDrop.dung.classList.remove('on');
  __mytDrop.feat.classList.remove('on');
}

// 组主勾选 = 组内细项全选；细项勾选回写主勾选（部分选中显示半选）。
function syncDungGroup(gi) {
  const g = DAILY_GROUPS[gi];
  const master = document.querySelector('#dailydgflat input[data-group="' + gi + '"]');
  if (!g || !master) return;
  let all = true, some = false;
  for (let i = 0; i < g.items.length; i++) {
    const cb = document.querySelector('#dungdrop input[data-item="' + g.items[i][0] + '"]');
    if (cb && cb.checked) some = true; else all = false;
  }
  master.checked = all;
  master.indeterminate = !all && some;
}

function syncAllDungeons() {
  const allBox = document.getElementById('dungselectall');
  if (!allBox) return;
  const items = document.querySelectorAll('#dungdrop input[data-item]');
  let checked = 0;
  for (let i = 0; i < items.length; i++) if (items[i].checked) checked++;
  allBox.checked = items.length > 0 && checked === items.length;
  allBox.indeterminate = checked > 0 && checked < items.length;
}

function buildDailyDrops() {
  if (__mytDrop) return;
  let dung = '<label class="tmchk dungselectall"><input type="checkbox" id="dungselectall" checked />一键全选 / 取消副本</label>';
  DAILY_GROUPS.forEach(function (g, gi) {
    dung += '<div class="dgrp">' + g.name + '</div><div class="mydtiles">';
    g.items.forEach(function (it) {
      dung += '<label class="tmchk"><input type="checkbox" value="' + it[0] + '" data-item="' + it[0]
        + '" data-group="' + gi + '" checked />' + it[1] + '</label>';
    });
    dung += '</div>';
  });
  let feat = '<div class="dgrp">其余功能</div><div class="mydtiles">';
  DAILY_FEATS.slice(5).forEach(function (f) {
    feat += '<label class="tmchk"><input type="checkbox" value="' + f[0] + '" data-feat="' + f[0] + '" checked />' + f[1] + '</label>';
  });
  feat += '</div>';

  const mk = function (id, html) {
    const el = document.createElement('div');
    el.id = id;
    el.className = 'mytdrop';
    el.innerHTML = html;
    document.body.appendChild(el);
    return el;
  };
  __mytDrop = { dung: mk('dungdrop', dung), feat: mk('featdrop', feat) };

  // 勾选联动（change 冒泡，平铺主勾选与浮层细项都走这里）
  document.addEventListener('change', function (ev) {
    const t = ev.target;
    if (!t || !t.getAttribute || !__mytDrop) return;
    if (t.id === 'dungselectall') {
      DAILY_GROUPS.forEach(function (g, gi) {
        g.items.forEach(function (it) {
          const cb = document.querySelector('#dungdrop input[data-item="' + it[0] + '"]');
          if (cb) cb.checked = t.checked;
        });
        syncDungGroup(gi);
      });
      t.indeterminate = false;
      return;
    }
    const gi = t.getAttribute('data-group');
    if (gi === null || gi === '') return;
    const idx = Number(gi);
    if (t.hasAttribute('data-item')) {
      syncDungGroup(idx);          // 浮层里细项变化 → 回写平铺主勾选
    } else if (t.hasAttribute('data-group') && document.getElementById('dailydgflat')
      && document.getElementById('dailydgflat').contains(t)) {
      const g = DAILY_GROUPS[idx];  // 平铺主勾选变化 → 同步整组细项
      if (g) {
        g.items.forEach(function (it) {
          const cb = document.querySelector('#dungdrop input[data-item="' + it[0] + '"]');
          if (cb) cb.checked = t.checked;
        });
        syncDungGroup(idx);
      }
    }
    syncAllDungeons();
  }, false);

  // 点浮层外面 / 点另一个「更多」时收起
  document.addEventListener('mousedown', function (ev) {
    if (!__mytDrop) return;
    if (!__mytDrop.dung.classList.contains('on') && !__mytDrop.feat.classList.contains('on')) return;
    const t = ev.target;
    if (t && t.closest && (t.closest('.mytdrop') || t.closest('.dropbtn'))) return;
    hideDailyDrop();
  }, true);
}

function toggleDailyDrop(btn) {
  buildDailyDrops();
  const side = btn.getAttribute('data-drop') === 'feat' ? 'feat' : 'dung';
  const el = __mytDrop[side];
  const wasOn = el.classList.contains('on');
  hideDailyDrop();
  if (wasOn) return;
  const col = btn.parentNode;
  const r = col.getBoundingClientRect();
  el.style.left = Math.round(r.left) + 'px';
  el.style.width = Math.round(r.width) + 'px';
  el.style.bottom = Math.round(window.innerHeight - r.top + 4) + 'px';
  el.classList.add('on');
}

// 天命兽子页：左→右依次是 多选组 / 指定副本 / 次数 / 日志 / 开始关闭。
// （用户要求"从右向左"的顺序，即开始按钮在最右）
function tmPanelHtml() {
  return '<div class="tmrow">'
    + '<label class="tmchk"><input type="checkbox" id="tmfruit" checked />吃活力果</label>'
    + '<label class="tmchk"><input type="checkbox" id="tmsoul" checked />武魂升级</label>'
    + '<label class="tmchk tmdisabled"><input type="checkbox" id="tmdual" disabled />双武魂刷</label>'
    + '<select id="tmdung" class="tmctl"><option value="0">全部</option></select>'
    + '<input id="tmcount" class="tmctl" type="number" min="0" value="0" />'
    + '<span class="tmhint">0=无限</span>'
    + '<div id="tmlog" class="tmlog">未运行</div>'
    + '<button type="button" class="tmbtn" id="tmstart">开始</button>'
    + '</div>';
}

// 星魂子页：布局与天命兽相同，但只需要「吃活力果 + 刷副本次数」两个标记。
// 名称/顺序与游戏 STONE_LIMIT_NAME 一致：["无","地","水","火","风","暗","电","冰","土",...] → [1..7]
const STAR_STONES = [
  { k: '地', c: '#b25f14' },
  { k: '水', c: '#2f6fd0' },
  { k: '火', c: '#d63a2f' },
  { k: '风', c: '#2f9e44' },
  { k: '暗', c: '#7048e8' },
  { k: '电', c: '#b8900f' },
  { k: '冰', c: '#2f8fd0' }
];

function starPanelHtml() {
  let stones = '';
  for (let i = 0; i < STAR_STONES.length; i++) {
    stones += '<span class="stone" id="stone' + (i + 1)
      + '" style="color:' + STAR_STONES[i].c + '">' + STAR_STONES[i].k + ' -</span>';
  }
  return '<div class="tmrow">'
    + '<label class="tmchk"><input type="checkbox" id="starfruit" checked />吃活力果</label>'
    + '<span class="tmhint">刷副本次数</span>'
    + '<input id="starcount" class="tmctl" type="number" min="0" value="0" />'
    + '<span class="tmhint">0=无限</span>'
    + '<div id="starlog" class="tmlog">未运行</div>'
    + '<button type="button" class="tmbtn" id="starstart">开始</button>'
    + '</div>'
    + '<div class="tmrow stonerow">'
    + '<span class="tmhint">星魂石</span>' + stones
    + '<span class="tmhint" id="stondiag" style="color:#c00"></span>'
    + '</div>';
}

function lotusPanelHtml() {
  // 统一用天命兽的 tmrow/tmlog 样式（用户要求所有功能运行日志同一套 UI）
  return '<div class="tmrow">'
    + '<div id="lotuslog" class="tmlog">未运行</div>'
    + '<button type="button" class="tmbtn" id="lotusstart">开始</button>'
    + '</div>';
}

// 基础子页：左侧绿色=当前出战武魂 + 属性，右侧红色=普工连击/帧率60 勾选（勾选即开启）。
// 现时活动子页：双相归一玩法（自动左右接掉落月光，每天最多 3 次，接满目标积分完成）。
function currentPanelHtml() {
  return '<div class="tmrow">'
    + '<div id="sxlog" class="tmlog">未运行</div>'
    + '<button type="button" class="tmbtn" id="sxstart">双相归一玩法</button>'
    + '</div>';
}

function basicPanelHtml() {
  return '<div class="basicwrap">'
    + '<div class="basicleft">'
    + '<div class="soultitle" id="soultitle">出战武魂：-</div>'
    + '<div class="soulinfo" id="soulinfo">未进入游戏</div>'
    + '<div class="soultitle" id="controllerstatus">主控板状态：检测中…</div>'
    + '<div class="soultitle" id="curpass">当前副本ID：-</div>'
    + '</div>'
    + '<div class="basicright">'
    + '<label class="tmchk"><input type="checkbox" id="jchainchk" />普工连击</label>'
    + '<label class="tmchk"><input type="checkbox" id="fpschk" />帧率60</label>'
    + '</div>'
    + '</div>';
}

// 魂器捕捉子页：下拉列出全部"魂器裂魂"武魂（不再自动选魂）+ 开始/关闭 + 日志。
function catchPanelHtml() {
  return '<div class="tmrow">'
    + '<select id="catchsoul" class="tmctl"><option value="0" disabled selected>请选择武魂</option></select>'
    + '<span class="tmhint">指定武魂</span>'
    + '<div id="catchlog" class="tmlog">未运行</div>'
    + '<button type="button" class="tmbtn" id="catchstart">开始</button>'
    + '</div>';
}

// 校场PK 子页设置：离线规则默认可用；勾选 AI 后按局势异步请求主控模型。
function pkPanelHtml() {
  return '<div class="tmrow">'
    + '<span class="tmhint">PK局数</span>'
    + '<input id="pkcount" class="tmctl" type="number" min="1" max="999" value="1" />'
    + '<label class="tmchk"><input type="checkbox" id="pkai" />启用AI决策</label>'
    + '<label class="tmchk"><input type="checkbox" id="pktrack" checked />追踪敌人</label>'
    + '<div id="pklog" class="tmlog">未运行</div>'
    + '<button type="button" class="tmbtn" id="pkstart">开始</button>'
    + '</div>';
}

// 测试PK 子页设置：使用公平约战模式（创建房间→邀请好友/多开自匹配），适合 AI vs AI、人 vs AI 测试。
function testPkPanelHtml() {
  return '<div class="tmrow">'
    + '<span class="tmhint">PK局数</span>'
    + '<input id="tpkcount" class="tmctl" type="number" min="1" max="999" value="1" />'
    + '<label class="tmchk"><input type="checkbox" id="tpkai" />启用AI决策</label>'
    + '<label class="tmchk"><input type="checkbox" id="tpktrack" checked />追踪敌人</label>'
    + '<label class="tmchk"><input type="checkbox" id="tpkfair" checked />公平约战模式</label>'
    + '<div id="tpklog" class="tmlog">未运行</div>'
    + '<button type="button" class="tmbtn" id="tpkstart">开始测试PK</button>'
    + '</div>';
}

// 统一的发送：简单命令传字符串，带配置的传对象
function sendMenuCmd(data) {
  const gf = document.getElementById('gf');
  try { window.__mytMenuLast = (typeof data === 'string' ? data : data.cmd); } catch (e) { /* 诊断用 */ }
  try { if (gf) gf.contentWindow.postMessage({ mytCommand: data }, '*'); } catch (e) { /* ignore */ }
  try { ipcRenderer.send('game-menu-command', data); } catch (e) { /* ignore */ }
}

// 菜单条上方的临时提示（"请选择武魂"等），3 秒后自动消失。
// 只在 wrapper 帧有 body/菜单条；game 帧不调用（避免误用）。
let __mytHintTimer = null;
function notify(msg) {
  try {
    let el = document.getElementById('mythint');
    if (!el) {
      el = document.createElement('div');
      el.id = 'mythint';
      document.body.appendChild(el);
    }
    el.textContent = String(msg);
    el.style.display = 'block';
    if (__mytHintTimer) clearTimeout(__mytHintTimer);
    __mytHintTimer = setTimeout(function () { el.style.display = 'none'; }, 3000);
  } catch (e) { /* ignore */ }
}

function buildMenuBar() {
  const bar = document.getElementById('menubar');
  if (!bar || bar.childElementCount > 0) return;   // 幂等：重复注入不叠加
  const gf = document.getElementById('gf');

  const farm = SHEETS[1];
  const subTabs = farm.subs.map(function (s, i) {
    return '<button type="button" class="msub' + (i === 0 ? ' on' : '') + '" data-sub="' + s.id + '">' + s.label + '</button>';
  }).join('');
  const subPanes = farm.subs.map(function (s, i) {
    const inner = s.id === 'tm' ? tmPanelHtml()
      : (s.id === 'star' ? starPanelHtml()
      : (s.id === 'lotus' ? lotusPanelHtml()
      : (s.id === 'daily' ? dailyPanelHtml()
      : (s.id === 'capture' ? catchPanelHtml() : s.items.map(btnHtml).join('')))));
    return '<div class="msubpane' + (i === 0 ? ' on' : '') + '" data-subpane="' + s.id + '">'
      + inner + '</div>';
  }).join('');
  const pk = SHEETS[2];
  const pkSubTabs = pk.subs.map(function (s, i) {
    return '<button type="button" class="msub' + (i === 0 ? ' on' : '')
      + '" data-sub="pk-' + s.id + '">' + s.label + '</button>';
  }).join('');
  const pkSubPanes = pk.subs.map(function (s, i) {
    const inner = s.id === 'test' ? testPkPanelHtml() : pkPanelHtml();
    return '<div class="msubpane' + (i === 0 ? ' on' : '')
      + '" data-subpane="pk-' + s.id + '">' + inner + '</div>';
  }).join('');
  const other = SHEETS[3];
  const otherSubTabs = other.subs.map(function (s, i) {
    return '<button type="button" class="msub' + (i === 0 ? ' on' : '')
      + '" data-sub="other-' + s.id + '">' + s.label + '</button>';
  }).join('');
  const otherSubPanes = other.subs.map(function (s, i) {
    const inner = s.id === 'current' ? currentPanelHtml()
      : (s.items || []).map(btnHtml).join('')
        + '<div class="other-status" id="otherstatus">答题：未运行 · 躲猫猫：未运行</div>';
    return '<div class="msubpane' + (i === 0 ? ' on' : '')
      + '" data-subpane="other-' + s.id + '">' + inner + '</div>';
  }).join('');

  bar.innerHTML =
    '<div id="mtabs">' + SHEETS.map(function (s, i) {
      return '<button type="button" class="mtab' + (i === 0 ? ' on' : '') + '" data-sheet="' + s.id + '">' + s.label + '</button>';
    }).join('') + '</div>'
    + '<div id="mpanes">'
    + '<div class="mpane on" data-pane="basic">' + basicPanelHtml() + '</div>'
    + '<div class="mpane" data-pane="farm">'
    + '<div id="msubs">' + subTabs + '</div><div id="msubpanes">' + subPanes + '</div>'
    + '</div>'
    + '<div class="mpane" data-pane="pk">'
    + '<div class="msubs">' + pkSubTabs + '</div><div class="msubpanes">' + pkSubPanes + '</div>'
    + '</div>'
    + '<div class="mpane" data-pane="other">'
    + '<div class="msubs">' + otherSubTabs + '</div><div class="msubpanes">' + otherSubPanes + '</div>'
    + '</div>'
    + '</div>';

  // PK 面板必须与天命兽一致：子页签行在上、配置行在下。
  // 运行时注入更具体的选择器，确保即使 game-window.js 注入的通用规则被覆盖也生效。
  const pkPaneStyle = document.createElement('style');
  pkPaneStyle.textContent = '.mpane[data-pane="pk"].on,.mpane[data-pane="other"].on{flex-direction:column!important;flex-wrap:nowrap!important;gap:0!important;align-items:stretch!important;align-content:flex-start!important}'
    + '.mpane[data-pane="pk"] .msubs,.mpane[data-pane="other"] .msubs{flex:0 0 26px!important;flex-basis:26px!important;width:100%!important;min-width:100%!important;height:26px!important;display:flex!important;background:#f5f5f5!important;border-bottom:1px solid #cccccc!important;gap:0!important}'
    + '.mpane[data-pane="pk"] .msubpanes,.mpane[data-pane="other"] .msubpanes{flex:0 0 72px!important;flex-basis:72px!important;width:100%!important;height:72px!important;display:flex!important;overflow:hidden!important}';
  document.head.appendChild(pkPaneStyle);

  buildDailyDrops();   // 「更多」浮层挂在 body 上（fixed 定位，避免被菜单条 overflow 裁掉）

  bar.addEventListener('click', function (ev) {
    const t = ev.target;
    if (!t || !t.classList) return;
    if (t.classList.contains('mtab')) {
      const tabs = bar.querySelectorAll('.mtab');
      for (let i = 0; i < tabs.length; i++) tabs[i].classList.toggle('on', tabs[i] === t);
      const panes = bar.querySelectorAll('.mpane');
      for (let i = 0; i < panes.length; i++) {
        panes[i].classList.toggle('on', panes[i].getAttribute('data-pane') === t.getAttribute('data-sheet'));
      }
      return;
    }
    if (t.classList.contains('msub')) {
      const subBar = t.parentNode;
      const paneBar = subBar && subBar.nextElementSibling;
      if (!subBar || !paneBar) return;
      const subs = subBar.querySelectorAll('.msub');
      for (let i = 0; i < subs.length; i++) subs[i].classList.toggle('on', subs[i] === t);
      const panes = paneBar.querySelectorAll('.msubpane');
      for (let i = 0; i < panes.length; i++) {
        panes[i].classList.toggle('on', panes[i].getAttribute('data-subpane') === t.getAttribute('data-sub'));
      }
      // 魂器捕捉子页：切过来时刷新"指定武魂"下拉（捕捉面板数据可能刚同步）
      if (t.getAttribute('data-sub') === 'capture') requestCatchSouls();
      return;
    }
    if (t.classList && t.classList.contains('dropbtn')) {
      toggleDailyDrop(t);
      return;
    }
    if (t.id === 'dailystart') {
      // 只收集"勾上"的项：浮层细项（副本）+ 平铺/浮层（功能），同值去重。
      const pass = [], feats = [], seen = {};
      const add = function (k, v, arr) { if (!seen[k]) { seen[k] = 1; arr.push(v); } };
      [].forEach.call(document.querySelectorAll('#dungdrop input[data-item]:checked'), function (e) {
        add('p' + e.value, e.value, pass);
      });
      [].forEach.call(document.querySelectorAll('#dailyfeatflat input:checked, #featdrop input:checked'), function (e) {
        add('f' + e.value, e.value, feats);
      });
      sendMenuCmd({ cmd: 'daily_config', opts: 'pass=' + pass.join(',') + ';feat=' + feats.join(',') });
      return;
    }
    if (t.id === 'pkstart') {
      const count = Math.max(1, Math.min(999, parseInt((document.getElementById('pkcount') || {}).value, 10) || 1));
      const ai = !!(document.getElementById('pkai') && document.getElementById('pkai').checked);
      const track = !!(document.getElementById('pktrack') && document.getElementById('pktrack').checked);
      sendMenuCmd({ cmd: 'pk_config', opts: 'count=' + count + ';ai=' + (ai ? 1 : 0) + ';track=' + (track ? 1 : 0) });
      return;
    }
    if (t.id === 'tpkstart') {
      const count = Math.max(1, Math.min(999, parseInt((document.getElementById('tpkcount') || {}).value, 10) || 1));
      const ai = !!(document.getElementById('tpkai') && document.getElementById('tpkai').checked);
      const track = !!(document.getElementById('tpktrack') && document.getElementById('tpktrack').checked);
      const fair = !!(document.getElementById('tpkfair') && document.getElementById('tpkfair').checked);
      sendMenuCmd({ cmd: 'pk_test_config', opts: 'count=' + count + ';ai=' + (ai ? 1 : 0) + ';track=' + (track ? 1 : 0) + ';fair=' + (fair ? 1 : 0) });
      return;
    }
    if (t.id === 'tmstart') {
      const val = function (id) { const e = document.getElementById(id); return e ? e.value : ''; };
      const checked = function (id) { const e = document.getElementById(id); return !!(e && e.checked); };
      const opts = 'count=' + (val('tmcount') || '0')
        + ';dungeon=' + (val('tmdung') || '0')
        + ';fruit=' + (checked('tmfruit') ? '1' : '0')
        + ';soul=' + (checked('tmsoul') ? '1' : '0');
      sendMenuCmd({ cmd: 'tm_config', opts: opts });
      return;
    }
    if (t.id === 'starstart') {
      const val = function (id) { const e = document.getElementById(id); return e ? e.value : ''; };
      const checked = function (id) { const e = document.getElementById(id); return !!(e && e.checked); };
      const opts = 'count=' + (val('starcount') || '0')
        + ';fruit=' + (checked('starfruit') ? '1' : '0');
      sendMenuCmd({ cmd: 'star_config', opts: opts });
      return;
    }
    if (t.id === 'sxstart') {
      sendMenuCmd({ cmd: 'sx_config', opts: 'action=toggle' });
      return;
    }
    if (t.id === 'lotusstart') {
      sendMenuCmd('lotus');
      return;
    }
    if (t.id === 'catchstart') {
      const val = function (id) { const e = document.getElementById(id); return e ? e.value : ''; };
      const soul = String(val('catchsoul') || '0');
      if (soul === '0') {
        notify('请先选择要捕捉的武魂');
        return;
      }
      sendMenuCmd({ cmd: 'catch_config', opts: 'soul=' + soul });
      return;
    }
    if (t.classList.contains('mbtn')) {
      sendMenuCmd(t.getAttribute('data-cmd'));
    }
  });

  // 基础页勾选（普工连击/帧率60）→ 勾选即开启、取消即关闭
  bar.addEventListener('change', function (ev) {
    const t = ev.target;
    if (!t || !t.id) return;
    if (t.id === 'jchainchk') { sendMenuCmd('jchain'); return; }
    if (t.id === 'fpschk') { sendMenuCmd('fps'); return; }
  });
}

// 天命兽副本列表（SWF 推送过来），等下拉框出现后填入
let tmDungeonData = '';
function populateTMDungeons() {
  const sel = document.getElementById('tmdung');
  if (!sel || !tmDungeonData || sel.options.length > 1) return;
  tmDungeonData.split(',').forEach(function (pair) {
    const kv = pair.split('|');
    if (kv.length !== 2) return;
    const op = document.createElement('option');
    op.value = kv[0];
    op.textContent = kv[1];
    sel.appendChild(op);
  });
}

// 魂器捕捉武魂列表（SWF 推送过来），等下拉框出现后填入
let catchSoulData = '';
let catchReqCount = 0;
function populateCatchSouls() {
  const sel = document.getElementById('catchsoul');
  if (!sel || !catchSoulData || sel.options.length > 1) return;
  catchSoulData.split(',').forEach(function (pair) {
    const kv = pair.split('|');
    if (kv.length !== 2) return;
    const op = document.createElement('option');
    op.value = kv[0];
    op.textContent = kv[1];
    sel.appendChild(op);
  });
}

function requestCatchSouls() {
  catchReqCount++;
  try { ipcRenderer.send('game-menu-catchsouls-request'); } catch (e) { /* ignore */ }
}

// SWF 侧返回 "key=1|key=0|..."，兼容旧的 JSON 格式
function parseMenuState(json) {
  const text = String(json || '');
  if (text.charAt(0) === '{') {
    try { return JSON.parse(text); } catch (e) { return {}; }
  }
  const o = {};
  text.split('|').forEach(function (p) {
    const eq = p.indexOf('=');
    if (eq < 1) return;
    const k = p.slice(0, eq);
    const v = p.slice(eq + 1);
    if (v === '1' || v === 'true') o[k] = true;
    else if (v === '0' || v === 'false') o[k] = false;
    else if (/^-?\d+(\.\d+)?$/.test(v)) o[k] = Number(v);
    else o[k] = v;
  });
  return o;
}

function formatPKStatus(s) {
  const rounds = Number(s.pkrounds) || 0;
  const max = Number(s.pkmax) || 1;
  return String(s.pkstatus || (s.pkrunning ? '运行中' : '未运行'))
    + ' | 局数 ' + rounds + '/' + max + ' | ' + (s.pkai ? 'AI模式' : '离线规则')
    + ' | ' + (s.pktrack ? '追踪开启' : '追踪关闭')
    + (s.pkdecision ? ' | AI:' + String(s.pkdecision) : '')
    + (lastPKAIStatus ? ' | ' + lastPKAIStatus : '');
}

function formatDailyDiagnostic(s) {
  const values = String(s.dtinfo || '').split('~');
  const mode = values[0] || 'idle';
  const phase = values[1] || '未运行';
  const question = Number(values[2]) || 0;
  const correct = Number(values[3]) || 0;
  const total = Number(values[4]) || 15;
  const last = values[5] || '';
  let line;
  if (mode === 'quiz') line = '煮酒单测：' + phase + ' · ' + question + '/' + total + '题 · 正确' + correct + (last ? ' · ' + last : '');
  else if (mode === 'catchcat') line = '躲猫猫单测：' + phase + (last ? ' · ' + last : '');
  else if (mode === 'daily') line = '一键日常：' + phase + (question > 0 ? ' · 煮酒' + question + '/' + total + '题' : '')
    + (last ? ' · ' + last : '');
  else line = '答题：未运行 · 躲猫猫：未运行' + (last ? ' · 上次：' + last : '');
  return line + (lastMainAgentStatus ? ' · 主控板：' + lastMainAgentStatus : '');
}

function applyMenuState(s) {
  lastMenuState = s || {};
  const buttons = document.querySelectorAll('#menubar .mbtn');
  for (let i = 0; i < buttons.length; i++) {
    const b = buttons[i];
    const def = BTN[b.getAttribute('data-cmd')];
    if (!def || !def.state) continue;
    const on = !!s[def.state];
    b.classList.toggle('on', on);
    let text;
    if (def.text) text = def.text(s);
    else if (on && def.onText) text = def.onText;
    else if (on) text = '停止' + def.label;
    else text = def.label;
    b.textContent = text;
  }

  // 日常面板：副本分组多选 + 功能勾选 + 一键日常按钮
  const dailyStart = document.getElementById('dailystart');
  if (dailyStart) {
    const running = !!s.dailyrunning;
    dailyStart.textContent = running ? '停止日常' : '一键日常';
    dailyStart.classList.toggle('on', running);
  }
  const dailyLog = document.getElementById('dailylog');
  if (dailyLog) {
    dailyLog.textContent = (s.dailyrunning ? '运行中' : '未运行')
      + (s.dailystage ? ' | 阶段 ' + s.dailystage : '')
      + (s.dailystage === 'ACT' ? ' | ' + formatDailyDiagnostic(s) : '');
  }
  const otherStatus = document.getElementById('otherstatus');
  if (otherStatus) {
    const up = (s.soulupstatus && s.soulupstatus !== '未运行') ? ' · 升级：' + s.soulupstatus : '';
    otherStatus.textContent = formatDailyDiagnostic(s) + up;
  }
  const pkStart = document.getElementById('pkstart');
  if (pkStart) {
    const running = !!s.pkrunning;
    pkStart.textContent = running ? '停止PK' : '开始PK';
    pkStart.classList.toggle('on', running);
  }
  const pkLog = document.getElementById('pklog');
  if (pkLog) {
    const rounds = Number(s.pkrounds) || 0;
    const max = Number(s.pkmax) || 1;
    const mode = s.pkai ? 'AI模式' : '离线规则';
    const tracking = s.pktrack ? '追踪开启' : '追踪关闭';
    pkLog.textContent = String(s.pkstatus || (s.pkrunning ? '运行中' : '未运行'))
      + ' | 局数 ' + rounds + '/' + max + ' | ' + mode + ' | ' + tracking
      + (s.pkdecision ? ' | AI:' + String(s.pkdecision) : '')
      + (lastPKAIStatus ? ' | ' + lastPKAIStatus : '');
  }

  // 测试PK面板：开始/关闭按钮 + 局数/模式日志
  const tpkStart = document.getElementById('tpkstart');
  if (tpkStart) {
    const running = !!s.tpkrunning;
    tpkStart.textContent = running ? '停止测试PK' : '开始测试PK';
    tpkStart.classList.toggle('on', running);
  }
  const tpkLog = document.getElementById('tpklog');
  if (tpkLog) {
    const rounds = Number(s.tpkrounds) || 0;
    const max = Number(s.tpkmax) || 1;
    const mode = s.tpkai ? 'AI模式' : '离线规则';
    const tracking = s.tpktrack ? '追踪开启' : '追踪关闭';
    const fair = s.tpkfair ? '公平约战' : '普通模式';
    tpkLog.textContent = String(s.tpkstatus || (s.tpkrunning ? '运行中' : '未运行'))
      + ' | 局数 ' + rounds + '/' + max + ' | ' + mode + ' | ' + tracking + ' | ' + fair
      + (s.tpkdecision ? ' | AI:' + String(s.tpkdecision) : '');
  }

  // 天命兽面板：开始/关闭按钮 + 副本次数日志
  const start = document.getElementById('tmstart');
  if (start) {
    const running = !!s.tmrunning;
    start.textContent = running ? '关闭' : '开始';
    start.classList.toggle('on', running);
  }
  const logEl = document.getElementById('tmlog');
  if (logEl) {
    const rounds = Number(s.tmrounds) || 0;
    const max = Number(s.tmmax) || 0;
    const clears = Number(s.tmclears) || 0;
    const dungeon = String(s.tmdungeon || '');
    logEl.textContent = (s.tmrunning ? '运行中' : '未运行')
      + ' | 已刷 ' + rounds + (max > 0 ? '/' + max : '') + ' 次'
      + (dungeon ? ' | ' + dungeon + ' ' + clears + '/10' : '');
  }

  // 现时活动面板：双相归一玩法按钮 + 完成次数/积分/剩余次数日志
  const sxStart = document.getElementById('sxstart');
  if (sxStart) {
    const sxRunning = !!s.sxrunning;
    sxStart.textContent = sxRunning ? '停止双相归一玩法' : '双相归一玩法';
    sxStart.classList.toggle('on', sxRunning);
  }
  const sxLog = document.getElementById('sxlog');
  if (sxLog) {
    const sxDone = Number(s.sxdone) || 0;
    const sxLeft = Number(s.sxleft) || 0;
    const sxScore = Number(s.sxscore) || 0;
    const sxGoal = Number(s.sxgoal) || 40;
    sxLog.textContent = String(s.sxstatus || (s.sxrunning ? '运行中' : '未运行'))
      + ' | 已完成 ' + sxDone + '/3 次 | 积分 ' + sxScore + '/' + sxGoal
      + ' | 剩余次数 ' + sxLeft;
  }

  const lotusStart = document.getElementById('lotusstart');
  if (lotusStart) {
    const running = !!s.lotusrunning;
    lotusStart.textContent = running ? '关闭' : '开始';
    lotusStart.classList.toggle('on', running);
  }
  const lotusLog = document.getElementById('lotuslog');
  if (lotusLog) {
    const floor = Number(s.lotusfloor) || 0;
    lotusLog.textContent = String(s.lotusstatus || '未运行')
      + ' | ' + (floor > 0 ? '第' + floor + '/220层' : '220层挑战')
      + ' | 连续失败 ' + (Number(s.lotusfails) || 0) + '/10';
  }

  // 星魂面板：开始/关闭按钮 + 副本次数日志（布局与天命兽相同）
  const starStart = document.getElementById('starstart');
  if (starStart) {
    const running = !!s.starrunning;
    starStart.textContent = running ? '关闭' : '开始';
    starStart.classList.toggle('on', running);
  }
  const starLog = document.getElementById('starlog');
  if (starLog) {
    const rounds = Number(s.starrounds) || 0;
    const max = Number(s.starmax) || 0;
    starLog.textContent = (s.starrunning ? '运行中' : '未运行')
      + ' | 已刷 ' + rounds + (max > 0 ? '/' + max : '') + ' 次';
  }
  // 7 种星魂石数量（地水火风暗电冰），SWF 每次 mytState 实时带回来
  const stones = String(s.stones || '').split(',');
  let anyStone = false;
  for (let i = 0; i < STAR_STONES.length; i++) {
    const el = document.getElementById('stone' + (i + 1));
    if (!el) continue;
    const n = stones.length > i ? stones[i] : '';
    if (n !== '' && !isNaN(Number(n))) anyStone = true;
    el.textContent = STAR_STONES[i].k + ' '
      + (n !== '' && !isNaN(Number(n)) ? Number(n).toLocaleString() : '-');
  }
  // 星魂石全部读不到时附上 SWF 诊断（cls:null / inst:null / noMethod / err:...），便于排查
  const sd = document.getElementById('stondiag');
  if (sd) sd.textContent = anyStone ? '' : (' [' + String(s.stondiag || 'no-data') + ']');

  // 基础页：普工连击 / 帧率60 勾选（勾选=开启）
  const jc = document.getElementById('jchainchk');
  if (jc) jc.checked = !!s.jchain;
  const fp = document.getElementById('fpschk');
  if (fp) fp.checked = Number(s.fps) >= 60;
  // 基础页：当前出战武魂 + 属性
  const soulTitle = document.getElementById('soultitle');
  if (soulTitle) soulTitle.textContent = '出战武魂：' + String(s.soulname || '-');
  const soulInfo = document.getElementById('soulinfo');
  if (soulInfo) soulInfo.textContent = String(s.soulinfo || '未进入游戏');
  updateMainControllerStatus();
  const curPass = document.getElementById('curpass');
  if (curPass) {
    const pid = Number(s.curpass) || 0;
    curPass.textContent = '当前副本ID：' + (pid > 0 ? pid : '-');
  }

  // 魂器捕捉面板：开始/关闭按钮 + 捕获日志
  const catchStart = document.getElementById('catchstart');
  if (catchStart) {
    const running = !!s.capture;
    catchStart.textContent = running ? '关闭' : '开始';
    catchStart.classList.toggle('on', running);
  }
  // 武魂列表经 mytState 的 catchsouls 键投递（~ 替代 |），填进下拉框
  const cs = String(s.catchsouls || '');
  if (cs && cs.indexOf('~') >= 0) {
    const sel = document.getElementById('catchsoul');
    if (sel && sel.options.length <= 1) {
      catchSoulData = cs.split('~').join('|');
      populateCatchSouls();
    }
  }
  const catchLog = document.getElementById('catchlog');
  if (catchLog) {
    const rounds = Number(s.catchrounds) || 0;
    let txt = (s.capture ? '运行中' : '未运行')
      + ' | 已捕获 ' + rounds + ' 次';
    // 武魂下拉为空时附上 SWF 诊断（ctrl:null / cfg:noCfg / n=0 等 + 调用次数），便于排查
    const diag = String(s.catchdiag || '');
    const calls = Number(s.catchcalls) || 0;
    const sel = document.getElementById('catchsoul');
    if (sel && sel.options.length <= 1 && (diag || calls > 0 || catchReqCount > 0)) {
      txt += ' [' + diag + ' calls=' + calls + ' req=' + catchReqCount + ']';
    }
    catchLog.textContent = txt;
  }
}

function updateMainControllerStatus() {
  const controllerStatus = document.getElementById('controllerstatus');
  if (!controllerStatus) return;
  controllerStatus.textContent = '主控板状态：' + (mainControllerConnected ? '已连接' : '未连接');
  controllerStatus.classList.toggle('controller-offline', !mainControllerConnected);
}

// Order matters: the wrapper's data: URL contains the iframe src (with "game.html"
// in it), so the data: check must come first.
if (loc.indexOf('data:') === 0) {
  // --- wrapper (top) frame ---
  // preload 跑在 DOM 解析之前，等 menu 容器就位再填按钮。
  function initMenu() {
    buildMenuBar();
    updateMainControllerStatus();
    populateTMDungeons();
    populateCatchSouls();
    // 菜单建好后主动向 game frame 要一次副本列表（hookReady 可能早于这里）
    try { ipcRenderer.send('game-menu-tmdungeons-request'); } catch (e) { /* ignore */ }
    // 魂器捕捉武魂列表同样在菜单建好后要一次；若 SWF/游戏还没就绪，
    // 结果为空，持续重试直到非空（不设上限，进入游戏后必能取到）。
    requestCatchSouls();
    const catchRetry = setInterval(function () {
      const sel = document.getElementById('catchsoul');
      if (sel && sel.options.length > 1) { clearInterval(catchRetry); return; }
      requestCatchSouls();
    }, 5000);
  }
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', initMenu);
  } else {
    initMenu();
  }
  ipcRenderer.on('game-menu-tmdungeons', function (e, text) {
    tmDungeonData = String(text || '');
    populateTMDungeons();
  });
  ipcRenderer.on('game-menu-catchsouls', function (e, text) {
    catchSoulData = String(text || '');
    populateCatchSouls();
  });
  ipcRenderer.on('game-menu-state', function (e, json) {
    try { applyMenuState(parseMenuState(json)); } catch (err) { /* ignore */ }
  });
  ipcRenderer.on('game-menu-controller-status', function (e, value) {
    mainControllerConnected = !!(value && value.connected);
    updateMainControllerStatus();
  });
  ipcRenderer.on('game-menu-agent-status', function (e, value) {
    if (value && value.kind === 'pk') {
      const PK_SOURCES = { local: '本地缓存', ai: 'AI分析', heuristic: '知识库规则' };
      const PK_STYLES = { aggressive: '压制', balanced: '均衡', kite: '风筝', counter: '反打' };
      const PK_MODES = { press: '压上', kite: '风筝', bait: '引诱', burst: '爆发', retreat: '撤退' };
      const matchup = value.matchup ? ' ' + String(value.matchup) : '';
      if (value.phase === 'command') {
        // 实时指挥：意图 + 理由 + 模型耗时（error 字段承载摘要文本）。
        lastPKAIStatus = '指挥:' + (PK_MODES[value.style] || value.style) + ' ' + String(value.error || '').slice(0, 30);
      } else if (value.phase === 'plan' || value.phase === 'adjust') {
        lastPKAIStatus = (value.phase === 'adjust' ? '中场调整' : '对位方案') + matchup
          + ' ' + (PK_SOURCES[value.source] || value.source) + '/' + (PK_STYLES[value.style] || value.style || '-');
      } else if (value.ok) {
        lastPKAIStatus = value.phase === 'act' ? 'AI动作=' + String(value.attack || 'wait') : '经验已保存';
      } else if (value.action === 'adjust') {
        return; // 调整失败时保持原方案，不覆盖状态
      } else lastPKAIStatus = 'AI未就绪：' + String(value.error || '未知错误').slice(0, 45);
      const pk = document.getElementById('pklog');
      if (pk) pk.textContent = formatPKStatus(lastMenuState);
      return;
    }
    const kind = value && value.kind === 'quiz' ? '煮酒' : '躲猫猫';
    if (value && value.action === 'bridge') {
      lastMainAgentStatus = value.ok ? '客户端主控桥接已就绪' : '客户端主控桥接缺失';
    } else if (value && value.action === 'learn') {
      lastMainAgentStatus = value.ok
        ? kind + '答案已入库(' + (Number(value.recordCount) || 0) + '条)'
        : kind + '入库确认失败：' + String(value.error || '未知错误').slice(0, 50);
    } else if (value && value.ok) {
      const source = value.source === 'local' ? '本地命中' : 'AI已返回';
      const answer = Number(value.answerIndex) > 0 ? '，选项' + value.answerIndex : '';
      lastMainAgentStatus = kind + source + answer;
    } else {
      lastMainAgentStatus = kind + '未完成：' + String(value && value.error || '无返回').slice(0, 50);
    }
    const el = document.getElementById('otherstatus');
    if (el) el.textContent = formatDailyDiagnostic(lastMenuState) + ' · ' + lastMainAgentStatus;
  });
  // SWF 提示（"请先进入游戏"等）显示在菜单条上方，3 秒后自动消失
  ipcRenderer.on('game-menu-notify', function (e, msg) {
    notify(msg);
  });
  [2000, 6000, 12000].forEach(function (ms) {
    later(ms, function () { send('top', evalJS(probes.topProbeJS)); });
  });
} else if (loc.indexOf('http') === 0) {
  // --- any http(s) frame (game.html, later navigations, ...) ---
  // SWF 用 ExternalInterface.addCallback 把 mytCommand/mytState 挂在承载它的
  // object 元素上。用 id 优先、querySelector 兜底找到它。
  function swfEl() {
    return document.getElementById('Loading')
      || document.getElementById('myt_hook')
      || document.querySelector('object,embed');
  }
  function diag(msg) {
    try { window.__mytDiag = (window.__mytDiag || '') + msg + '; '; } catch (e) { /* ignore */ }
    ipcRenderer.send('game-probe', { tag: 'menu-diag', json: String(msg).slice(0, 4000) });
  }
  function callSwf(method, arg) {
    const el = swfEl();
    if (!el) { if (method === 'mytCommand') diag(method + ': swfEl=null'); return null; }
    if (typeof el[method] !== 'function') {
      if (method === 'mytCommand' || method === 'mytCatchSouls' || method === 'mytTMDungeons') {
        diag(method + ': not a function on ' + el.tagName + '#' + el.id
          + ' (available=' + (window.__mytSwfReady ? 'yes' : 'no') + ')');
      }
      return null;
    }
    // 无参回调不能多传 undefined；需要多参数时用数组转发。
    try {
      if (Array.isArray(arg)) return el[method].apply(el, arg);
      return (arg === undefined) ? el[method]() : el[method](arg);
    }
    catch (e) {
      if (method === 'mytCommand' || method === 'mytTMDungeons') diag(method + ': threw ' + String(e));
      return null;   // mytState 在 SWF 忙时会偶发失败，静默跳过即可
    }
  }
  let lastPKConfigSignature = '';
  let lastPKConfigAt = 0;
  let lastSXConfigSignature = '';
  let lastSXConfigAt = 0;
  function runCmd(data, from) {
    let cmd, opts;
    if (data && typeof data === 'object') { cmd = String(data.cmd || ''); opts = String(data.opts || ''); }
    else { cmd = String(data || ''); opts = ''; }
    diag('cmd=' + cmd + ' from=' + from);
    if (cmd === 'daily_config') callSwf('mytDailyStart', opts);
    else if (cmd === 'pk_config') {
      // sendMenuCmd uses postMessage and IPC as transport fallbacks; when both
      // reach this frame, do not interpret the duplicate start as a stop toggle.
      const now = Date.now();
      if (opts === lastPKConfigSignature && now - lastPKConfigAt < 300) {
        diag('duplicate pk_config ignored from=' + from);
        return;
      }
      lastPKConfigSignature = opts;
      lastPKConfigAt = now;
      callSwf('mytPKStart', opts);
    }
    else if (cmd === 'sx_config') {
      // 同 pk_config：postMessage 与 IPC 两条链路都会到达，300ms 内相同签名只执行一次（启停切换不能被重复触发抵消）
      const sxNow = Date.now();
      if (opts === lastSXConfigSignature && sxNow - lastSXConfigAt < 300) {
        diag('duplicate sx_config ignored from=' + from);
        return;
      }
      lastSXConfigSignature = opts;
      lastSXConfigAt = sxNow;
      callSwf('mytSXStart', opts);
    }
    else if (cmd === 'tm_config') callSwf('mytTMStart', opts);
    else if (cmd === 'star_config') callSwf('mytStarStart', opts);
    else if (cmd === 'catch_config') callSwf('mytCatchStart', opts);
    else callSwf('mytCommand', cmd);
  }

  // SWF 侧提示（如"请先进入游戏"）→ 主进程 → wrapper 显示在菜单条上方
  window.mytNotify = function (msg) {
    ipcRenderer.send('game-menu-notify', String(msg));
  };
  if (isMytGameFrame) {
    window.mytDailyLog = function (message) {
      ipcRenderer.send('game-daily-log', String(message || '').slice(0, 400));
    };
  }

  // Hook 侧请求只向本机主进程发送；模型密钥不会进入游戏 frame。
  if (isMytGameFrame) window.mytDailyAgentRequest = require('./daily-agent-bridge').createDailyAgentBridge({
    invoke: function (payload) { return ipcRenderer.invoke('game-agent-request', payload); },
    fetch: function (route, init) { return fetch(route, init); },
    log: function (message) {
      diag(message);
      ipcRenderer.send('game-daily-log', '[agent-diag] ' + message);
    },
    status: function (value) { ipcRenderer.send('game-agent-status', value); },
    schedule: function (ms, callback) {
      const timer = setTimeout(callback, ms);
      timers.push(timer);
      return function () {
        clearTimeout(timer);
        const index = timers.indexOf(timer);
        if (index >= 0) timers.splice(index, 1);
      };
    },
    callResult: function (kind, requestId, resultJson) {
      // mytState 忙时允许静默失败；学习确认则必须明确记录缺失/异常。
      const el = swfEl();
      if (!el || typeof el.mytDailyAgentResult !== 'function') {
        diag('mytDailyAgentResult missing id=' + requestId);
        return false;
      }
      try { return el.mytDailyAgentResult(kind, requestId, resultJson); }
      catch (_) {
        diag('mytDailyAgentResult threw id=' + requestId);
        return false;
      }
    }
  });
  if (isMytGameFrame) window.mytDailyBridgeReady = function () {
    const ready = typeof window.mytDailyAgentRequest === 'function';
    diag('daily-agent-bridge=' + (ready ? 'ready' : 'missing'));
    ipcRenderer.send('game-agent-status', {
      kind: 'quiz',
      requestId: 'bridge-ready',
      action: 'bridge',
      ok: ready,
      source: 'client',
      error: ready ? '' : 'mytDailyAgentRequest missing'
    });
  };
  // 校场 PK：开局方案/中场调整/经验走主控板（模型 + 武魂知识库）；逐帧动作由
  // pk-agent-bridge 里的本地战术大脑同步返回，不经过 IPC，也不调用模型。
  const pkBridge = isMytGameFrame ? createPKAgentBridge({
    invoke: function (payload) { return ipcRenderer.invoke('game-agent-request', payload); },
    fetch: function (payload) {
      // 与答题一致：IPC 直达主进程为主，HTTP 代理兜底，避免相对路径 fetch 挂起。
      return fetch('/www_sjsj/myt/launcher/pk/decision', {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        cache: 'no-store',
        body: JSON.stringify(payload)
      }).then(function (response) { return response.json(); });
    },
    status: function (value) { ipcRenderer.send('game-agent-status', value); },
    replay: function (payload) { return ipcRenderer.invoke('game-agent-request', payload); },
    log: diag,
    callResult: function (requestId, resultJson) { callSwf('mytPKAIResult', [requestId, resultJson]); }
  }) : null;
  if (isMytGameFrame) window.mytPKAIRequest = function (requestId, payloadText) {
    pkBridge.request(requestId, payloadText);
  };
  if (isMytGameFrame) window.mytPKBrainTick = function (payloadText) {
    return pkBridge.tick(payloadText);
  };

  // SWF 侧 ExternalInterface.call("mytHookReady") 会落到这个全局函数。
  window.mytHookReady = function () {
    window.__mytSwfReady = true;
    const el = swfEl();
    diag('hookReady swfEl=' + (el ? el.tagName + '#' + el.id : 'null')
      + ' cb: cmd=' + (el && typeof el.mytCommand)
      + ' state=' + (el && typeof el.mytState)
      + ' tmstart=' + (el && typeof el.mytTMStart)
      + ' tmdung=' + (el && typeof el.mytTMDungeons)
      + ' dailyAgent=' + (el && typeof el.mytDailyAgentResult));
    // 副本列表推给 wrapper 填"指定副本"下拉框
    const dlist = callSwf('mytTMDungeons');
    diag('mytTMDungeons len=' + String(dlist || '').length + ' head=' + String(dlist || '').slice(0, 40));
    ipcRenderer.send('game-menu-tmdungeons', String(dlist || ''));
    // 魂器捕捉武魂列表（不再自动选魂，下拉框需列出全部裂魂武魂）
    const clist = callSwf('mytCatchSouls');
    diag('mytCatchSouls len=' + String(clist || '').length + ' head=' + String(clist || '').slice(0, 40));
    ipcRenderer.send('game-menu-catchsouls', String(clist || ''));
    ipcRenderer.send('game-menu-state', String(callSwf('mytState') || ''));
  };

  // wrapper 直接 postMessage 过来的命令（不依赖 webContents.send 到子 frame）
  window.addEventListener('message', function (ev) {
    const d = ev.data;
    if (!d || typeof d !== 'object' || !d.mytCommand) return;
    runCmd(d.mytCommand, 'postMessage');
  });

  ipcRenderer.on('game-menu-command', function (e, data) {
    runCmd(data, 'ipc');
  });
  ipcRenderer.on('game-menu-tmdungeons-request', function () {
    const dlist = callSwf('mytTMDungeons');
    diag('dungeons-request len=' + String(dlist || '').length);
    ipcRenderer.send('game-menu-tmdungeons', String(dlist || ''));
  });
  ipcRenderer.on('game-menu-catchsouls-request', function () {
    const clist = callSwf('mytCatchSouls');
    diag('catchsouls-request len=' + String(clist || '').length);
    ipcRenderer.send('game-menu-catchsouls', String(clist || ''));
  });

  // 登录器状态由游戏 frame 通过资源代理同源查询；主控板不可达时菜单显示未连接。
  function probeMainController() {
    if (!isMytGameFrame) return;
    function report(value) {
      ipcRenderer.send('game-menu-controller-status', {
        connected: !!(value && value.ok && value.service === 'maiyatang-game-session'),
        port: Number(value && value.port) || 0,
        transport: value && value.port ? 'proxy' : 'ipc'
      });
    }
    fetch('/www_sjsj/myt/launcher/session', { method: 'GET', cache: 'no-store' })
      .then(function (response) { if (!response.ok) throw new Error('HTTP ' + response.status); return response.json(); })
      .then(function (value) {
        if (!value || value.service !== 'maiyatang-game-session') throw new Error('unexpected session response');
        report(value);
      })
      .catch(function () {
        ipcRenderer.invoke('game-session-status').then(report)
          .catch(function () { ipcRenderer.send('game-menu-controller-status', { connected: false }); });
      });
  }
  probeMainController();
  const controllerTimer = setInterval(probeMainController, 5000);
  timers.push(controllerTimer);

  // 定时把 SWF 状态推给 wrapper（按钮文案/高亮）。SWF 还没加载完时 callSwf
  // 返回 null，跳过即可，下一拍自然补上。
  later(1500, function () {
    const t = setInterval(function () {
      const s = callSwf('mytState');
      if (s) ipcRenderer.send('game-menu-state', String(s));
    }, 800);
    timers.push(t);
  });

  [2000, 5000, 10000, 18000, 30000].forEach(function (ms) {
    later(ms, function () { send('game', evalJS(probes.gameProbeJS)); });
  });
  later(12000, function () {
    send('live', evalJS(probes.gameLivenessJS));
    // Adaptive liveness check:
    // - First 30s (6 ticks): every 5s while game loads (dense)
    // - After that: every 2 minutes (sparse, reduces CPU for multi-instance)
    // - Stop after 10 minutes (game is stable)
    let ticks = 0;
    (function loop() {
      ticks++;
      if (ticks > 11) return;  // ~10 minutes total, then stop
      const wait = ticks <= 6 ? 5000 : 120000;
      const t = setTimeout(function () {
        send('live', evalJS(probes.gameLivenessJS));
        loop();
      }, wait);
      timers.push(t);
    })();
  });
}

// Frame going away (navigation/close): drop pending probes so they don't fire
// into a destroyed document.
window.addEventListener('pagehide', function () {
  for (let i = 0; i < timers.length; i++) clearTimeout(timers[i]);
  timers.length = 0;
});
