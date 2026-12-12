'use strict';

// 校场 PK 战术大脑。
//
// 分工：大模型只做慢而贵的事——开局前结合武魂知识库分析「我方武魂 vs 敌方武魂」，
// 产出一套打法方案（风格、站位、起手、连招、保命、需要躲的敌方技能）；战斗中每隔
// 十几秒按战况做一次调整。每 100ms 一次的逐帧操作由本模块在本地决定：读 Hook 送来的
// 实时快照，按方案选动作，并模拟人的反应延迟。输出与 Hook applyPKAIDecision 的动作
// 白名单一致（moveX/moveY ∈ {-1,0,1}，attack ∈ j/kj/skill/wait），Hook 侧仍会再校验。
//
// 实时指挥（可选，约每秒 2 次）：模型读 describe() 生成的紧凑战况，给出几秒内有效的
// 战术意图（压上/风筝/引诱反打/爆发/撤退、站位、优先技能、额外要躲的技能），
// 由 setIntent() 叠加在方案上；过期自动回到方案本身。逐帧动作仍在本地决定。
//
// 纯函数 + 可注入随机数，node 下可直接测试（tools/test-pk-brain.js）。

const STYLES = ['aggressive', 'balanced', 'kite', 'counter'];
const REACTIONS = ['dodge', 'retreat', 'interrupt', 'ignore'];
const COMBO_WHEN = ['opener', 'punish', 'burst', 'any'];
const Y_TOLERANCE = 12;
const COMBO_WINDOW_MS = 1600;
const PUNISH_WINDOW_MS = 450;
const ADJUST_INTERVAL_MS = 15000;
const INTENT_MODES = ['press', 'kite', 'bait', 'burst', 'retreat'];
const INTENT_LABELS = { press: '压上', kite: '风筝', bait: '引诱', burst: '爆发', retreat: '撤退' };
const INTENT_STYLE = { press: 'aggressive', kite: 'kite', bait: 'counter', burst: 'aggressive', retreat: 'kite' };
const EVENT_WINDOW_MS = 2000;

const CONTROL_WORDS = /眩晕|晕眩|定身|击飞|浮空|冰冻|冻结|束缚|禁锢|沉默|恐惧|击倒|倒地|石化|麻痹|减速|击退|拉回|吸附/;
const MOBILITY_WORDS = /冲刺|突进|位移|闪现|跃|跳|瞬移|冲锋|后撤|翻滚|遁/;
const DEFENSE_WORDS = /无敌|霸体|护盾|格挡|免疫|回复|恢复|吸血|减伤|绝对防御/;

function num(value, fallback) {
  const n = Number(value);
  return Number.isFinite(n) ? n : fallback;
}

function clamp(value, min, max, fallback) {
  return Math.max(min, Math.min(max, num(value, fallback)));
}

// 档位 1-6 中真正配了主动技能的槽位；未提供档案时视为都可用（由 Hook 再校验）。
function availableSlots(profile) {
  const slots = profile && Array.isArray(profile.slots) ? profile.slots : null;
  const set = Object.create(null);
  if (!slots || !slots.length) {
    for (let i = 1; i <= 6; i++) set[i] = true;
    return set;
  }
  slots.forEach(function (entry) {
    const slot = Number(entry && entry.slot);
    if (Number.isInteger(slot) && slot >= 1 && slot <= 6
      && entry && Array.isArray(entry.skills) && entry.skills.length) set[slot] = true;
  });
  return set;
}

function slotList(value, available, max) {
  const out = [];
  (Array.isArray(value) ? value : []).forEach(function (item) {
    const slot = Number(item);
    if (Number.isInteger(slot) && slot >= 1 && slot <= 6 && available[slot]
      && out.indexOf(slot) < 0 && out.length < max) out.push(slot);
  });
  return out;
}

// 连招允许同一槽位重复出现（例如 3-J-3），但长度有上限。
function comboSlots(value, available) {
  const out = [];
  (Array.isArray(value) ? value : []).forEach(function (item) {
    const slot = Number(item);
    if (Number.isInteger(slot) && slot >= 1 && slot <= 6 && available[slot] && out.length < 5) out.push(slot);
  });
  return out;
}

function text(value, max) { return String(value == null ? '' : value).slice(0, max); }

// 把模型/缓存/启发式给出的方案统一成安全、完整的结构。旧字段
// prioritySlots/normalHitsBeforeSkill/kjRange 保留，旧版 Hook 只读这三项。
function normalizePlan(raw, profile) {
  raw = raw && typeof raw === 'object' ? raw : {};
  const available = availableSlots(profile);
  const combos = [];
  (Array.isArray(raw.combos) ? raw.combos : []).forEach(function (combo) {
    if (!combo || typeof combo !== 'object' || combos.length >= 4) return;
    const slots = comboSlots(combo.slots, available);
    if (!slots.length) return;
    combos.push({
      name: text(combo.name, 20),
      slots: slots,
      when: COMBO_WHEN.indexOf(String(combo.when)) >= 0 ? String(combo.when) : 'any'
    });
  });
  const threats = [];
  (Array.isArray(raw.threats) ? raw.threats : []).forEach(function (threat) {
    if (!threat || typeof threat !== 'object' || threats.length >= 8) return;
    const name = text(threat.name, 20).trim();
    if (!name) return;
    threats.push({
      name: name,
      reaction: REACTIONS.indexOf(String(threat.reaction)) >= 0 ? String(threat.reaction) : 'dodge'
    });
  });
  let priority = slotList(raw.prioritySlots, available, 6);
  if (!priority.length) for (let s = 1; s <= 6; s++) if (available[s]) priority.push(s);
  return {
    style: STYLES.indexOf(String(raw.style)) >= 0 ? String(raw.style) : 'balanced',
    preferredRange: clamp(raw.preferredRange, 30, 400, 60),
    opener: comboSlots(raw.opener, available).slice(0, 4),
    combos: combos,
    pokeSlots: slotList(raw.pokeSlots, available, 6),
    escapeSlots: slotList(raw.escapeSlots, available, 3),
    finisherSlots: slotList(raw.finisherSlots, available, 6),
    prioritySlots: priority,
    normalHitsBeforeSkill: Math.round(clamp(raw.normalHitsBeforeSkill, 1, 5, 2)),
    kjRange: clamp(raw.kjRange, 60, 220, 120),
    retreatHpBelow: clamp(raw.retreatHpBelow, 0, 0.8, 0.3),
    burstEnemyHpBelow: clamp(raw.burstEnemyHpBelow, 0, 0.8, 0.35),
    reactionMs: Math.round(clamp(raw.reactionMs, 120, 400, 200)),
    threats: threats,
    notes: text(raw.notes, 240)
  };
}

// 实时指挥给出的意图：全部字段白名单化，非法值丢弃。
function normalizeIntent(raw) {
  raw = raw && typeof raw === 'object' ? raw : {};
  const mode = String(raw.mode || '');
  if (INTENT_MODES.indexOf(mode) < 0) return null;
  const next = [];
  (Array.isArray(raw.next) ? raw.next : []).forEach(function (item) {
    const slot = Number(item);
    if (Number.isInteger(slot) && slot >= 1 && slot <= 6 && next.indexOf(slot) < 0 && next.length < 4) next.push(slot);
  });
  const avoid = [];
  (Array.isArray(raw.avoid) ? raw.avoid : []).forEach(function (item) {
    const name = text(item, 20).trim();
    if (name && avoid.length < 3) avoid.push(name);
  });
  const range = Number(raw.range);
  return {
    mode: mode,
    range: Number.isFinite(range) && range > 0 ? clamp(range, 30, 400, 60) : 0,
    next: next,
    avoid: avoid,
    ttl: Math.round(clamp(raw.ttl, 800, 4000, 2000)),
    why: text(raw.why, 40)
  };
}

// 从知识库技能描述里解析满级攻击倍率，用作伤害估计（没有就按 CD 粗估）。
function multiplierOf(textValue) {
  let best = 0;
  String(textValue || '').replace(/攻击倍率(\d+)%/g, function (_, n) { best = Math.max(best, Number(n)); return _; });
  return best;
}

function kbSkillLines(soul) {
  // soul.text 每行一个技能：“[active] 名称：描述 ...”。
  const lines = Object.create(null);
  String(soul && soul.text || '').split('\n').forEach(function (line) {
    const m = /^\[(\w+)\]\s*([^：:]+)[：:](.*)$/.exec(line);
    if (m) lines[m[2].trim()] = { role: m[1], text: m[3] };
  });
  return lines;
}

function profileSkills(profile) {
  const out = [];
  (profile && Array.isArray(profile.slots) ? profile.slots : []).forEach(function (entry) {
    const skill = entry && Array.isArray(entry.skills) ? entry.skills[0] : null;
    if (skill) out.push({ slot: Number(entry.slot), skill: skill });
  });
  return out;
}

// 没有模型或模型失败时的打法：只依据真实技能数据和知识库描述，不编造。
function heuristicPlan(profile, mySoul, enemySoul) {
  const myLines = kbSkillLines(mySoul);
  const enemyLines = kbSkillLines(enemySoul);
  const skills = profileSkills(profile).map(function (item) {
    const kb = myLines[String(item.skill.name || '')] || null;
    const desc = kb ? kb.text : '';
    const reach = Math.abs(num(item.skill.x, 0) + num(item.skill.rangeX, 0)) || num(item.skill.rangeR, 0);
    return {
      slot: item.slot,
      name: String(item.skill.name || ''),
      reach: reach,
      cd: num(item.skill.coolTime, 0),
      power: multiplierOf(desc) || Math.min(600, 150 + num(item.skill.coolTime, 0) / 40),
      control: CONTROL_WORDS.test(desc),
      mobility: MOBILITY_WORDS.test(desc),
      defense: DEFENSE_WORDS.test(desc)
    };
  });
  const byPower = skills.slice().sort(function (a, b) { return b.power - a.power; });
  const control = skills.filter(function (s) { return s.control; });
  const longRange = skills.filter(function (s) { return s.reach >= 250; });
  const enemyNames = Object.keys(enemyLines);
  const enemyLong = enemyNames.filter(function (name) {
    return /远程|射|弹|箭|飞|直线|召唤/.test(enemyLines[name].text);
  }).length;
  let style = 'balanced';
  if (longRange.length >= 2 && enemyLong <= 1) style = 'kite';
  else if (enemyLong >= 2 && longRange.length <= 1) style = 'aggressive';
  const threats = enemyNames.filter(function (name) {
    const line = enemyLines[name];
    return line.role !== 'passive' && name !== '普通攻击'
      && (CONTROL_WORDS.test(line.text) || multiplierOf(line.text) >= 480);
  }).sort(function (a, b) {
    return multiplierOf(enemyLines[b].text) - multiplierOf(enemyLines[a].text);
  }).slice(0, 6).map(function (name) {
    return { name: name, reaction: CONTROL_WORDS.test(enemyLines[name].text) ? 'dodge' : 'retreat' };
  });
  const opener = control.length ? [control[0].slot] : [];
  if (byPower.length && opener.indexOf(byPower[0].slot) < 0) opener.push(byPower[0].slot);
  const combos = [];
  if (control.length && byPower.length) {
    combos.push({ name: '控制接爆发', when: 'punish',
      slots: [control[0].slot].concat(byPower.filter(function (s) { return s.slot !== control[0].slot; })
        .slice(0, 2).map(function (s) { return s.slot; })) });
  }
  if (byPower.length >= 2) {
    combos.push({ name: '收割', when: 'burst', slots: byPower.slice(0, 3).map(function (s) { return s.slot; }) });
  }
  return normalizePlan({
    style: style,
    preferredRange: style === 'kite' ? Math.min(320, Math.max(160, longRange[0] ? longRange[0].reach * 0.8 : 200)) : 60,
    opener: opener,
    combos: combos,
    pokeSlots: longRange.map(function (s) { return s.slot; }),
    escapeSlots: skills.filter(function (s) { return s.mobility || s.defense; }).map(function (s) { return s.slot; }),
    finisherSlots: byPower.map(function (s) { return s.slot; }),
    prioritySlots: byPower.map(function (s) { return s.slot; }),
    normalHitsBeforeSkill: 2,
    kjRange: 120,
    retreatHpBelow: 0.3,
    burstEnemyHpBelow: 0.35,
    reactionMs: 200,
    threats: threats,
    notes: '本地启发式方案（未使用模型）'
  }, profile);
}

// 与 Hook mythkF9.skillCanReach 的兜底判定保持一致，Hook 在按键前还会用游戏自己的
// SkillHitTestControl 复核，所以这里偏保守即可。
function skillReaches(skill, ax, ay) {
  const method = num(skill.hitTestMethod, 0);
  if (method === 2) {
    const r = num(skill.rangeR, 0);
    return r > 0 && ax * ax + ay * ay < r * r * 0.7;
  }
  if (method === 1) {
    const rx = Math.abs(num(skill.x, 0) + num(skill.rangeX, 0)) - 12;
    const ry = Math.max(12, Math.abs(num(skill.rangeY, 0)) / 2 - 5);
    return ax < rx && ay < ry;
  }
  return ax < 100 && ay < 30;
}

function gridFree(grid, x, y) {
  if (!grid || !grid.available || !Array.isArray(grid.rows)) return true;
  const cx = Math.floor(x / num(grid.cellWidth, 1)) - num(grid.originX, 0);
  const cy = Math.floor(y / num(grid.cellHeight, 1)) - num(grid.originY, 0);
  const row = grid.rows[cy];
  if (typeof row !== 'string' || cx < 0 || cx >= row.length) return true;
  return row.charAt(cx) !== '1';
}

function canStep(obs, mx, my) {
  // 与 Hook applyPKAIDecision 的碰撞探测距离一致（x±24, y±18）。
  return gridFree(obs.grid, num(obs.me.x, 0) + mx * 24, num(obs.me.y, 0) + my * 18);
}

function action(moveX, moveY, attack, slot, intent, reason) {
  return {
    moveX: moveX, moveY: moveY, attack: attack,
    skillSlot: attack === 'skill' ? slot : 0,
    holdMs: 120, intent: intent, reason: String(reason || '').slice(0, 60)
  };
}

function freshState(matchKey) {
  return {
    matchKey: matchKey, plan: null, planSource: '', startedAt: 0, lastNow: 0,
    combo: null, comboUntil: 0, openerDone: false,
    enemySkill: 0, enemySkillName: '', castSeenAt: 0, recoverUntil: 0,
    dodgeUntil: 0, dodgeX: 0, dodgeY: 0, counterWaitSince: 0,
    lastHp: -1, lastEnemyHp: -1, lastAttack: null, jHits: 0,
    dealt: 0, taken: 0, dodges: 0, skillUse: Object.create(null), takenBy: Object.create(null),
    dealtBy: Object.create(null), lastAdjustAt: 0, adjustDealt: 0, adjustTaken: 0, adjustments: 0,
    hpRatio: 1, enemyHpRatio: 1, lastIntent: '',
    intent: null, intentUntil: 0, intentsApplied: 0, events: []
  };
}

// 可复现的伪随机源：同一场次用同一 seed，回放/评测时动作序列一致。
function makeRandom(seed) {
  let a = (Number(seed) >>> 0) || 1;
  return function () {
    a = (a + 0x6D2B79F5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function createBrain(options) {
  options = options || {};
  let random = typeof options.random === 'function' ? options.random
    : (options.seed != null ? makeRandom(options.seed) : Math.random);
  let state = freshState('');

  function ensure(matchKey) {
    const key = String(matchKey || '');
    if (state.matchKey !== key) state = freshState(key);
    return state;
  }

  function pushEvent(s, now, textValue) {
    s.events.push({ at: now, text: textValue });
    while (s.events.length && (s.events.length > 8 || now - s.events[0].at > EVENT_WINDOW_MS)) s.events.shift();
  }

  // 意图的有效期从“模型看到的那一帧”算起（observedAt，游戏时间），而不是回包时刻：
  // 模型回得越慢，剩余有效期越短；已经整段过期的直接丢弃。
  function setIntent(matchKey, raw, observedAt) {
    const s = ensure(matchKey);
    const intent = normalizeIntent(raw);
    if (!intent) return null;
    const from = Number.isFinite(Number(observedAt)) ? Number(observedAt) : s.lastNow;
    if (from + intent.ttl <= s.lastNow) return null;
    s.intent = intent;
    s.intentUntil = from + intent.ttl;
    s.intentsApplied++;
    s.combo = null;
    return intent;
  }

  // 方案 + 有效期内的意图 → 本拍实际使用的参数。
  function effectivePlan(s, now) {
    const plan = s.plan;
    if (!s.intent || now >= s.intentUntil) return { plan: plan, intent: null };
    const it = s.intent;
    const merged = Object.assign({}, plan, { style: INTENT_STYLE[it.mode] });
    if (it.range) merged.preferredRange = it.range;
    if (it.next.length) {
      const front = function (list) { return it.next.concat(list.filter(function (x) { return it.next.indexOf(x) < 0; })); };
      merged.prioritySlots = front(plan.prioritySlots);
      merged.finisherSlots = front(plan.finisherSlots);
      // 风筝/撤退时只消耗，指挥点名的技能当作远程消耗技能用。
      if (it.mode === 'kite' || it.mode === 'retreat') merged.pokeSlots = front(plan.pokeSlots);
    }
    if (it.avoid.length) {
      merged.threats = plan.threats.concat(it.avoid.map(function (name) { return { name: name, reaction: 'dodge' }; }));
    }
    if (it.mode === 'burst') merged.burstEnemyHpBelow = 1;
    if (it.mode === 'retreat') merged.retreatHpBelow = 1;
    return { plan: merged, intent: it };
  }

  function setPlan(matchKey, plan, source) {
    const s = ensure(matchKey);
    s.plan = plan;
    s.planSource = String(source || '');
    s.combo = null;
  }

  // 根据快照里的技能数据临时拼一份方案（Hook 还没发 plan 请求时使用）。
  function fallbackPlan(obs) {
    const slots = (obs.readySkills || []).map(function (sk) { return { slot: sk.slot, skills: [sk] }; });
    return heuristicPlan({ slots: slots }, null, null);
  }

  function track(s, obs, now) {
    const me = obs.me, enemy = obs.enemy;
    const hp = num(me.hp, 0), ehp = num(enemy.hp, 0);
    if (s.lastHp >= 0 && hp < s.lastHp) {
      const lost = s.lastHp - hp;
      s.taken += lost;
      const by = s.enemySkillName || (s.enemySkill ? 'skill' + s.enemySkill : '普攻');
      s.takenBy[by] = (s.takenBy[by] || 0) + lost;
      const pct = Math.round(lost / Math.max(1, num(me.maxHp, 1)) * 100);
      if (pct >= 5) pushEvent(s, now, '我被' + by + '打掉' + pct + '%');
    }
    if (s.lastEnemyHp >= 0 && ehp < s.lastEnemyHp) {
      const done = s.lastEnemyHp - ehp;
      s.dealt += done;
      const with_ = s.lastAttack || 'j';
      s.dealtBy[with_] = (s.dealtBy[with_] || 0) + done;
    }
    s.lastHp = hp;
    s.lastEnemyHp = ehp;
    s.hpRatio = hp / Math.max(1, num(me.maxHp, 1));
    s.enemyHpRatio = ehp / Math.max(1, num(enemy.maxHp, 1));
    const skill = num(enemy.skill, 0);
    if (skill > 0 && skill !== s.enemySkill) {
      s.enemySkill = skill;
      s.enemySkillName = text(enemy.skillName, 20);
      pushEvent(s, now, '敌起手' + (s.enemySkillName || ('技能' + skill)));
      // 人的反应：看到起手后过 reactionMs±抖动 才能做出反应。
      s.castSeenAt = now + Math.round(random() * 80);
    } else if (skill === 0 && s.enemySkill > 0) {
      s.enemySkill = 0;
      s.enemySkillName = '';
      s.recoverUntil = now + PUNISH_WINDOW_MS;
    }
  }

  function readyMap(obs) {
    const map = Object.create(null);
    (obs.readySkills || []).forEach(function (sk) {
      const slot = Number(sk && sk.slot);
      if (slot >= 1 && slot <= 6 && !map[slot]) map[slot] = sk;
    });
    return map;
  }

  function useSkill(s, slot, intent, reason) {
    s.skillUse[slot] = (s.skillUse[slot] || 0) + 1;
    s.lastAttack = 'slot' + slot;
    s.jHits = 0;
    return action(0, 0, 'skill', slot, intent, reason);
  }

  function firstReady(slots, ready, ax, ay) {
    for (let i = 0; i < slots.length; i++) {
      const sk = ready[slots[i]];
      if (sk && skillReaches(sk, ax, ay)) return slots[i];
    }
    return 0;
  }

  function threatOf(plan, name) {
    if (!name) return null;
    for (let i = 0; i < plan.threats.length; i++) {
      const t = plan.threats[i];
      if (name.indexOf(t.name) >= 0 || t.name.indexOf(name) >= 0) return t;
    }
    return null;
  }

  // 朝远离敌人的 Y 方向侧移；被墙挡住就换方向，两边都挡就后撤。
  function dodgeMove(obs, dy) {
    const prefer = dy > 0 ? -1 : (dy < 0 ? 1 : (random() < 0.5 ? -1 : 1));
    if (canStep(obs, 0, prefer)) return [0, prefer];
    if (canStep(obs, 0, -prefer)) return [0, -prefer];
    const back = num(obs.relative.dx, 0) >= 0 ? -1 : 1;
    if (canStep(obs, back, 0)) return [back, 0];
    return [0, 0];
  }

  function approach(obs, desiredX, ay, dy, dx, intent) {
    const ax = Math.abs(dx);
    if (ay > Y_TOLERANCE) {
      const my = dy > 0 ? 1 : -1;
      if (canStep(obs, 0, my)) return action(0, my, 'wait', 0, intent, '对齐Y轴');
    }
    const towards = dx > 0 ? 1 : -1;
    if (ax > desiredX + Y_TOLERANCE) {
      if (canStep(obs, towards, 0)) return action(towards, 0, 'wait', 0, intent, '接近');
    } else if (ax < desiredX - 25) {
      if (canStep(obs, -towards, 0)) return action(-towards, 0, 'wait', 0, intent, '拉开距离');
    }
    return action(0, 0, 'wait', 0, intent, '保持站位');
  }

  function step(obs) {
    if (!obs || typeof obs !== 'object' || !obs.me || !obs.enemy) return action(0, 0, 'wait', 0, 'idle', '无快照');
    obs.relative = obs.relative || {};
    const s = ensure(obs.matchKey);
    const now = num(obs.now, 0);
    if (!s.startedAt) { s.startedAt = now; s.lastAdjustAt = now; }
    s.lastNow = now;
    if (!s.plan) { s.plan = fallbackPlan(obs); s.planSource = 'fallback'; }
    const effective = effectivePlan(s, now);
    const plan = effective.plan;
    track(s, obs, now);

    const dx = num(obs.relative.dx, num(obs.enemy.x, 0) - num(obs.me.x, 0));
    const dy = num(obs.relative.dy, num(obs.enemy.y, 0) - num(obs.me.y, 0));
    const ax = Math.abs(dx), ay = Math.abs(dy);
    const jRange = clamp(obs.jRange, 18, 200, 45);
    const kjRange = clamp(obs.kjRange, 60, 220, plan.kjRange);
    const canTrack = obs.canTrack !== false;
    const ready = readyMap(obs);
    const reaction = plan.reactionMs;
    const result = decide();
    if (effective.intent) result.reason = ('[' + INTENT_LABELS[effective.intent.mode] + ']' + result.reason).slice(0, 60);
    if (result.intent === 'dodge' && s.lastIntent !== 'dodge') pushEvent(s, now, '我闪避');
    s.lastIntent = result.intent;
    if (result.attack === 'j' || result.attack === 'kj') { s.lastAttack = result.attack; s.jHits++; }
    return result;

    function decide() {
      // 1) 正在闪避：把这一步走完，避免左右横跳。
      if (now < s.dodgeUntil && (s.dodgeX || s.dodgeY)
        && canStep(obs, s.dodgeX, s.dodgeY)) return action(s.dodgeX, s.dodgeY, 'wait', 0, 'dodge', '闪避中');

      // 2) 敌方起手且我们在其范围内 → 按方案反应（打断/保命/侧移/后撤）。
      const threat = threatOf(plan, s.enemySkillName);
      const rx = num(obs.enemy.skillRangeX, 0), ry = num(obs.enemy.skillRangeY, 0);
      const threatX = (rx > 0 ? rx : 160) * 1.1 + 30;
      const threatY = Math.max(30, ry / 2 + 15);
      const castKnown = s.enemySkill > 0 && now - s.castSeenAt >= reaction;
      if (castKnown && ax <= threatX && ay <= threatY && !(threat && threat.reaction === 'ignore')) {
        if (threat && threat.reaction === 'interrupt') {
          const slot = firstReady(plan.opener.concat(plan.prioritySlots), ready, ax, ay);
          if (slot) return useSkill(s, slot, 'interrupt', '打断' + s.enemySkillName);
        }
        if ((threat || s.hpRatio < 0.5) && plan.escapeSlots.length) {
          const escape = plan.escapeSlots.filter(function (slot) { return ready[slot]; })[0];
          if (escape) { s.dodges++; return useSkill(s, escape, 'escape', '保命躲' + (s.enemySkillName || '技能')); }
        }
        let mv;
        if (threat && threat.reaction === 'retreat') {
          const back = dx >= 0 ? -1 : 1;
          mv = canStep(obs, back, 0) ? [back, 0] : dodgeMove(obs, dy);
        } else mv = dodgeMove(obs, dy);
        if (mv[0] || mv[1]) {
          s.dodgeX = mv[0]; s.dodgeY = mv[1];
          s.dodgeUntil = now + 300 + Math.round(random() * 120);
          s.dodges++;
          s.combo = null;
          return action(mv[0], mv[1], 'wait', 0, 'dodge', '躲' + (s.enemySkillName || '技能'));
        }
      }

      // 3) 飞行道具：预计 600ms 内命中就侧移。
      const hazards = Array.isArray(obs.hazards) ? obs.hazards : [];
      for (let i = 0; i < hazards.length; i++) {
        const h = hazards[i];
        const hx = num(h.x, 0) - num(obs.me.x, 0), hy = num(h.y, 0) - num(obs.me.y, 0);
        const vx = num(h.vx, 0);
        if (Math.abs(hy) > Math.max(20, num(h.rangeY, 0) / 2 + 12) || vx === 0) continue;
        const eta = -hx / vx; // 帧数（速度单位为每帧像素），30fps 下约 33ms/帧
        if (eta > 0 && eta * 33 < 600) {
          const mv = dodgeMove(obs, hy);
          if (mv[0] || mv[1]) {
            s.dodgeX = mv[0]; s.dodgeY = mv[1];
            s.dodgeUntil = now + 260;
            s.dodges++;
            return action(mv[0], mv[1], 'wait', 0, 'dodge', '躲飞行道具');
          }
        }
      }

      // 4) 连招进行中：下一招就绪且够得着就接上，否则用普攻填空，超时放弃。
      if (s.combo && s.combo.length && now < s.comboUntil) {
        const next = s.combo[0];
        if (ready[next] && skillReaches(ready[next], ax, ay)) {
          s.combo.shift();
          s.comboUntil = now + COMBO_WINDOW_MS;
          return useSkill(s, next, 'combo', '连招');
        }
        if (ay <= Y_TOLERANCE && ax <= jRange + Y_TOLERANCE) return action(0, 0, 'j', 0, 'combo', '连招间隙普攻');
      } else s.combo = null;

      const punish = now < s.recoverUntil || !!obs.enemy.stiff || num(obs.enemy.height, 0) < 0;
      const startCombo = function (when) {
        for (let i = 0; i < plan.combos.length; i++) {
          const c = plan.combos[i];
          if (c.when !== when && c.when !== 'any') continue;
          if (ready[c.slots[0]] && skillReaches(ready[c.slots[0]], ax, ay)) {
            s.combo = c.slots.slice(1);
            s.comboUntil = now + COMBO_WINDOW_MS;
            return useSkill(s, c.slots[0], 'combo', c.name || when);
          }
        }
        return null;
      };

      // 5) 敌人硬直/浮空/收招 → 惩罚。
      if (punish) {
        const c = startCombo('punish');
        if (c) return c;
        const slot = firstReady(plan.prioritySlots, ready, ax, ay);
        if (slot) return useSkill(s, slot, 'punish', '抓硬直');
      }

      // 6) 敌方残血 → 收割。
      if (s.enemyHpRatio <= plan.burstEnemyHpBelow) {
        const c = startCombo('burst');
        if (c) return c;
        const slot = firstReady(plan.finisherSlots.concat(plan.prioritySlots), ready, ax, ay);
        if (slot) return useSkill(s, slot, 'burst', '收割');
      }

      // 7) 起手：第一次接敌按方案出。
      if (!s.openerDone) {
        if (now - s.startedAt > 8000) s.openerDone = true;
        else if (plan.opener.length && ready[plan.opener[0]] && skillReaches(ready[plan.opener[0]], ax, ay)) {
          s.openerDone = true;
          s.combo = plan.opener.slice(1);
          s.comboUntil = now + COMBO_WINDOW_MS;
          return useSkill(s, plan.opener[0], 'opener', '起手');
        }
      }

      // 8) 残血且血量劣势 → 风筝：保持在敌方技能范围外，用远程技能/KJ 消耗。
      const losing = s.hpRatio <= plan.retreatHpBelow && s.enemyHpRatio > s.hpRatio + 0.1;
      const style = losing ? 'kite' : plan.style;
      const pokeSlot = firstReady(plan.pokeSlots, ready, ax, ay);
      if (style === 'kite') {
        if (pokeSlot) return useSkill(s, pokeSlot, 'poke', '远程消耗');
        const keep = Math.max(plan.preferredRange, (rx > 0 ? rx : 140) + 40);
        // 被贴近时先拉开，站稳在安全距离后再用 KJ 消耗。
        if (ax < keep - 25) return approach(obs, keep, ay, dy, dx, 'kite');
        if (ay <= Y_TOLERANCE && ax > jRange + Y_TOLERANCE && ax <= kjRange) return action(0, 0, 'kj', 0, 'poke', 'KJ消耗');
        if (!canTrack && ax > kjRange) return action(0, 0, 'wait', 0, 'kite', '不追踪');
        return approach(obs, keep, ay, dy, dx, 'kite');
      }

      // 9) 后发制人：站在敌方攻击范围外等它出手，等太久就主动压上。
      if (style === 'counter' && s.enemySkill === 0) {
        if (!s.counterWaitSince) s.counterWaitSince = now;
        if (now - s.counterWaitSince < 2500) {
          if (pokeSlot && random() < 0.3) return useSkill(s, pokeSlot, 'poke', '试探');
          return approach(obs, (rx > 0 ? rx : 140) + 30, ay, dy, dx, 'counter');
        }
        if (now - s.counterWaitSince > 5000) s.counterWaitSince = 0;
      } else s.counterWaitSince = 0;

      // 10) 常规：贴身 J 若干下后插技能；中距离 KJ 或远程技能；否则走位接近。
      const inJ = ay <= Y_TOLERANCE && ax <= jRange + Y_TOLERANCE;
      if (!inJ || s.jHits >= plan.normalHitsBeforeSkill) {
        const slot = firstReady(plan.prioritySlots, ready, ax, ay);
        if (slot) return useSkill(s, slot, 'skill', '技能');
      }
      if (inJ) return action(0, 0, 'j', 0, 'melee', 'J普攻');
      if (ay <= Y_TOLERANCE && ax <= kjRange && style !== 'aggressive') return action(0, 0, 'kj', 0, 'poke', 'KJ');
      if (!canTrack && ax > kjRange) return action(0, 0, 'wait', 0, 'hold', '不追踪');
      return approach(obs, style === 'balanced' || style === 'aggressive' ? jRange : plan.preferredRange,
        ay, dy, dx, 'approach');
    }
  }

  // 给实时指挥的紧凑战况（约 150 token）：数值取整、只写会影响决策的字段。
  function describe(obs) {
    const s = ensure(obs && obs.matchKey);
    if (!obs || !obs.me || !obs.enemy) return '';
    const now = num(obs.now, s.lastNow);
    const me = obs.me, enemy = obs.enemy;
    const pct = function (a, b) { return Math.round(num(a, 0) / Math.max(1, num(b, 1)) * 100) + '%'; };
    const dx = Math.round(num(enemy.x, 0) - num(me.x, 0)), dy = Math.round(num(enemy.y, 0) - num(me.y, 0));
    const flags = function (r) {
      return (r.stiff ? ' 硬直' : '') + (num(r.height, 0) < 0 ? ' 空中' : '');
    };
    const ready = (obs.readySkills || []).map(function (sk) {
      const reach = num(sk.hitTestMethod, 0) === 2 ? 'r' + Math.round(num(sk.rangeR, 0))
        : Math.round(Math.abs(num(sk.x, 0) + num(sk.rangeX, 0)));
      return sk.slot + String(sk.name || '') + '(' + reach + ')';
    });
    const casting = num(enemy.skill, 0) > 0
      ? ' 正放:' + (enemy.skillName || ('技能' + enemy.skill)) + '(范围' + Math.round(num(enemy.skillRangeX, 0)) + ')' : '';
    const events = s.events.filter(function (e) { return now - e.at <= EVENT_WINDOW_MS; }).map(function (e) {
      return e.text + '(' + ((now - e.at) / 1000).toFixed(1) + 's前)';
    });
    const intent = s.intent && now < s.intentUntil
      ? INTENT_LABELS[s.intent.mode] + ' 剩' + ((s.intentUntil - now) / 1000).toFixed(1) + 's' : '无';
    return [
      't=' + (Math.max(0, now - s.startedAt) / 1000).toFixed(1) + 's 敌相对我 dx=' + dx + ' dy=' + dy
        + ' J距' + Math.round(num(obs.jRange, 45)) + ' KJ距' + Math.round(num(obs.kjRange, 120)),
      '我 血' + pct(me.hp, me.maxHp) + ' 蓝' + pct(me.mp, me.maxMp) + flags(me),
      '敌 血' + pct(enemy.hp, enemy.maxHp) + casting + flags(enemy),
      '可用技能:' + (ready.length ? ready.join(' ') : '无'),
      '近况:' + (events.length ? events.join(';') : '无'),
      '当前意图:' + intent + ' 动作:' + (s.lastIntent || '-')
        + ' 累计输出' + Math.round(s.dealt) + ' 承伤' + Math.round(s.taken)
    ].join('\n');
  }

  function top(map, n) {
    return Object.keys(map).sort(function (a, b) { return map[b] - map[a]; }).slice(0, n)
      .map(function (k) { return { name: k, amount: Math.round(map[k]) }; });
  }

  function summary(matchKey) {
    const s = ensure(matchKey);
    return {
      planSource: s.planSource, style: s.plan ? s.plan.style : '',
      durationMs: Math.max(0, s.lastNow - s.startedAt),
      dealt: Math.round(s.dealt), taken: Math.round(s.taken), dodges: s.dodges,
      hpRatio: Math.round(s.hpRatio * 100) / 100, enemyHpRatio: Math.round(s.enemyHpRatio * 100) / 100,
      skillUse: Object.assign({}, s.skillUse),
      dealtBy: top(s.dealtBy, 5), takenBy: top(s.takenBy, 5), adjustments: s.adjustments,
      intentsApplied: s.intentsApplied
    };
  }

  // 中场调整：至少间隔 15 秒，且最近一段明显吃亏（承伤 > 输出×1.3）才请模型改方案。
  function adjustDue(matchKey) {
    const s = ensure(matchKey);
    if (!s.plan || s.lastNow - s.lastAdjustAt < ADJUST_INTERVAL_MS) return null;
    const dealt = s.dealt - s.adjustDealt, taken = s.taken - s.adjustTaken;
    s.lastAdjustAt = s.lastNow;
    s.adjustDealt = s.dealt;
    s.adjustTaken = s.taken;
    if (taken <= 0 || taken <= dealt * 1.3) return null;
    s.adjustments++;
    return Object.assign(summary(matchKey), { windowDealt: Math.round(dealt), windowTaken: Math.round(taken) });
  }

  // 换场时由桥按 matchKey 派生种子，保证同一场回放可复现。
  function setSeed(seed) { random = makeRandom(seed); }

  return { setPlan: setPlan, setIntent: setIntent, setSeed: setSeed, step: step, describe: describe, summary: summary,
    adjustDue: adjustDue, currentPlan: function () { return state.plan; },
    currentIntent: function () { return state.intent && state.lastNow < state.intentUntil ? state.intent : null; },
    lastNow: function () { return state.lastNow; }, matchKey: function () { return state.matchKey; } };
}

module.exports = {
  createBrain: createBrain,
  normalizePlan: normalizePlan,
  normalizeIntent: normalizeIntent,
  makeRandom: makeRandom,
  INTENT_MODES: INTENT_MODES,
  heuristicPlan: heuristicPlan,
  skillReaches: skillReaches,
  STYLES: STYLES,
  REACTIONS: REACTIONS
};
