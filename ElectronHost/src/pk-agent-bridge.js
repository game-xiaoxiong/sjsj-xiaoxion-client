'use strict';

// 游戏页（preload）里的校场 PK 桥：
//   - request(id, text)：Hook 的 plan/adjust/finish/act 请求，异步转主进程（模型 + 知识库），
//     结果经 callResult 回写 SWF。plan 请求一到就先装上本地启发式方案，模型方案回来再替换。
//   - tick(text)：Hook 每 100ms 同步调用一次，由本地战术大脑立即返回动作，不经过 IPC/模型。
//   - 动作掩码：每次决策前用 pk-mask 校验，越权动作降级为等待并计数（Hook 仍会再校验）。
//   - 回放：每拍记录紧凑观测 + 动作，批量写主进程（src/pk-replay.js），结算写场次元数据。
//   - 实时指挥：按模型实测延迟自适应频率（auto/hz2/hz1/event），关键事件可立即触发；
//     拿回几秒内有效的战术意图交给大脑。有效期从发出的那一帧算起，回包时已过期、
//     战况超过 3 秒或已换场则丢弃。
// 依赖全部注入，node 下可测（tools/test-pk-brain.js）。
const flashJson = require('./flash-json');
const pkBrain = require('./pk-brain');
const pkObs = require('./pk-obs');
const pkMask = require('./pk-mask');
const pkPolicy = require('./pk-policy');

const COMMAND_INTERVAL_MS = 500;
const COMMAND_SLOW_INTERVAL_MS = 1000;
const COMMAND_STALE_MS = 3000;
const COMMAND_BACKOFF_MS = 3000;
const COMMAND_MAX_FAILURES = 3;
const REPLAY_BATCH = 50;
const DEFAULT_CONFIG = {
  commander: { enabled: true, rateMode: 'auto', eventMinIntervalMs: 250 },
  replay: { enabled: true },
  policyMode: 'rule'
};

function num(value, fallback) {
  const n = Number(value);
  return Number.isFinite(n) ? n : fallback;
}

function clamp(value, min, max, fallback) {
  return Math.max(min, Math.min(max, num(value, fallback)));
}

function hashKey(text) {
  let h = 2166136261;
  for (let i = 0; i < text.length; i++) h = Math.imul(h ^ text.charCodeAt(i), 16777619);
  return h >>> 0;
}

function mergeConfig(base, input) {
  const out = {
    commander: Object.assign({}, base.commander),
    replay: Object.assign({}, base.replay),
    policyMode: base.policyMode
  };
  if (!input || typeof input !== 'object') return out;
  const c = input.commander && typeof input.commander === 'object' ? input.commander : {};
  if (c.enabled !== undefined) out.commander.enabled = !!c.enabled;
  if (['auto', 'hz2', 'hz1', 'event'].indexOf(String(c.rateMode)) >= 0) out.commander.rateMode = String(c.rateMode);
  out.commander.eventMinIntervalMs = clamp(c.eventMinIntervalMs, 100, 2000, out.commander.eventMinIntervalMs);
  const r = input.replay && typeof input.replay === 'object' ? input.replay : {};
  if (r.enabled !== undefined) out.replay.enabled = !!r.enabled;
  if (['rule', 'bc', 'hybrid'].indexOf(String(input.policyMode)) >= 0) out.policyMode = String(input.policyMode);
  return out;
}

function createPKAgentBridge(deps) {
  deps = deps || {};
  const brain = pkBrain.createBrain({ random: deps.random });
  const matches = Object.create(null);
  let lastMatchKey = '';
  const nowMs = typeof deps.now === 'function' ? deps.now : Date.now;
  let config = mergeConfig(DEFAULT_CONFIG, deps.config);

  // 实时指挥只在模型方案就绪后开启；失败退避与频率自适应分开记录。
  const command = {
    enabled: false, inFlight: false, seq: 0,
    nextAt: 0, lastSentAt: 0, backoffUntil: 0, failures: 0,
    sent: 0, applied: 0, stale: 0, failed: 0, totalMs: 0,
    promptTokens: 0, completionTokens: 0, cachedTokens: 0,
    eventSends: 0, modeChanges: 0, emaMs: 0, samples: 0, outcomes: [], mode: 'off'
  };
  const replay = {
    pending: [], matchKey: '', rows: 0, metas: 0, startedAt: 0, violations: 0,
    lastViolationLogAt: -10000, chain: Promise.resolve(), doneFor: ''
  };
  const events = { enemySkill: 0, hp: null, enemyHp: null, stiff: false, last: '' };
  let policyState = null;
  const policyStats = { picks: 0, fallbacks: 0, confidence: 0 };

  function log(text) { try { if (deps.log) deps.log(text); } catch (_) { /* ignore */ } }
  function status(value) { try { if (deps.status) deps.status(value); } catch (_) { /* ignore */ } }

  function invoke(payload) {
    let sent;
    try { sent = Promise.resolve(deps.invoke(payload)); }
    catch (error) { sent = Promise.reject(error); }
    return sent.then(function (result) {
      if (!result || typeof result.ok !== 'boolean') throw new Error('非主控板 PK 响应');
      return result;
    }).catch(function () {
      if (!deps.fetch) throw new Error('主控板不可用');
      return deps.fetch(payload).then(function (value) {
        if (!value || typeof value.ok !== 'boolean') throw new Error('非主控板 PK 响应');
        return value;
      });
    }).catch(function (error) {
      return { ok: false, error: String(error && error.message || error) };
    });
  }

  // ---------- 回放 ----------

  function flushReplay(matchKey) {
    const key = String(matchKey || replay.matchKey || '');
    if (!deps.replay || !replay.pending.length || !key) return Promise.resolve();
    const rows = replay.pending;
    replay.pending = [];
    let task;
    try { task = Promise.resolve(deps.replay({ kind: 'pk', action: 'replay', matchKey: key, rows: rows })); }
    catch (error) { task = Promise.reject(error); }
    replay.chain = replay.chain.then(function () { return task; }).catch(function (error) {
      log('[PK回放] 写入失败：' + String(error && error.message || error).slice(0, 80));
    });
    return replay.chain;
  }

  function recordTick(compactObs, action, intentMode, source) {
    if (!config.replay.enabled) return;
    if (compactObs.mk && compactObs.mk === replay.doneFor) return;
    if (!replay.startedAt) replay.startedAt = nowMs();
    replay.rows++;
    if (!deps.replay) return;
    replay.pending.push({
      o: compactObs,
      a: [num(action.moveX, 0), num(action.moveY, 0), String(action.attack || 'wait'), num(action.skillSlot, 0)],
      s: source || 'rule',
      i: intentMode || ''
    });
    if (replay.pending.length >= REPLAY_BATCH) flushReplay(replay.matchKey);
  }

  function sendMeta(meta) {
    if (!config.replay.enabled || !deps.replay || !meta) return Promise.resolve();
    replay.metas++;
    let task;
    try { task = Promise.resolve(deps.replay({ kind: 'pk', action: 'replay', meta: meta })); }
    catch (error) { task = Promise.reject(error); }
    return task.catch(function (error) {
      log('[PK回放] 元数据写入失败：' + String(error && error.message || error).slice(0, 80));
    });
  }

  function buildMeta(payload, stats) {
    const m = matches[String(payload.matchKey || '')] || null;
    const profile = m && m.profile ? m.profile : {};
    const plan = brain.currentPlan();
    return {
      matchKey: String(payload.matchKey || ''),
      startedAt: replay.startedAt || nowMs(),
      endedAt: nowMs(),
      durationMs: num(stats.durationMs, 0),
      outcome: String(payload.outcome || 'unknown'),
      souls: {
        me: String(profile.soulId || ''),
        enemy: String(m && m.enemySoulId || (profile.enemy && profile.enemy.soulId) || '')
      },
      levels: { me: num(profile.level, 0), enemy: num(profile.enemy && profile.enemy.level, 0) },
      profileKey: String(payload.profileKey || (m && m.profileKey) || ''),
      planSource: String(stats.planSource || ''),
      style: String(plan && plan.style || stats.style || ''),
      plan: plan || null,
      config: { commander: config.commander, replay: config.replay, policyMode: config.policyMode },
      rows: replay.rows,
      stats: stats
    };
  }

  // ---------- 场次 ----------

  function remember(payload) {
    const key = String(payload.matchKey || '');
    if (!key) return null;
    if (key !== lastMatchKey) {
      Object.keys(matches).forEach(function (k) { if (k !== key) delete matches[k]; });
      if (replay.matchKey && replay.pending.length) flushReplay(replay.matchKey);
      lastMatchKey = key;
      replay.matchKey = key;
      replay.doneFor = '';
      replay.rows = 0;
      replay.startedAt = 0;
      brain.setSeed(hashKey(key));
      events.enemySkill = 0; events.hp = null; events.enemyHp = null; events.stiff = false; events.last = '';
      command.lastSentAt = 0; command.nextAt = 0; command.backoffUntil = 0;
      command.emaMs = 0; command.samples = 0; command.outcomes = [];
    }
    if (!matches[key]) matches[key] = { profile: null, profileKey: '', enemySoulId: '', adjusting: false, matchup: '' };
    const m = matches[key];
    if (payload.profile && typeof payload.profile === 'object') m.profile = payload.profile;
    if (payload.profileKey) m.profileKey = String(payload.profileKey);
    if (payload.enemySoulId) m.enemySoulId = String(payload.enemySoulId);
    return m;
  }

  // ---------- 配置与指挥频率 ----------

  function applyConfig(input) {
    config = mergeConfig(config, input);
    updateMode('config');
    return config;
  }

  function intervalForMode() {
    if (!config.commander.enabled) return Infinity;
    const mode = config.commander.rateMode;
    if (mode === 'hz2') return COMMAND_INTERVAL_MS;
    if (mode === 'hz1') return COMMAND_SLOW_INTERVAL_MS;
    if (mode === 'event') return Infinity;
    // auto：按实测延迟分档；连续过期过多再降一档。
    const ema = command.emaMs;
    let interval = ema > 0 && ema >= 1500 ? Infinity
      : (ema >= 800 ? COMMAND_SLOW_INTERVAL_MS : COMMAND_INTERVAL_MS);
    if (command.outcomes.length >= 10) {
      const stale = command.outcomes.filter(function (o) { return o === 'stale'; }).length;
      if (stale / command.outcomes.length > 0.3) {
        interval = interval === COMMAND_INTERVAL_MS ? COMMAND_SLOW_INTERVAL_MS : Infinity;
      }
    }
    return interval;
  }

  function modeLabel(interval) {
    if (!config.commander.enabled) return 'off';
    if (!Number.isFinite(interval)) return 'event';
    return interval <= COMMAND_INTERVAL_MS ? '2Hz' : '1Hz';
  }

  function updateMode(reason) {
    const label = modeLabel(intervalForMode());
    if (label !== command.mode) {
      if (command.mode !== 'off') command.modeChanges++;
      command.mode = label;
      log('[PK指挥] 频率 ' + label + '（' + reason + '，延迟p50≈' + Math.round(command.emaMs) + 'ms）');
    }
  }

  function noteLatency(ms, outcome) {
    const value = Math.max(0, num(ms, 0));
    if (value > 0) {
      command.emaMs = command.samples === 0 ? value : command.emaMs * 0.7 + value * 0.3;
      command.samples++;
    }
    command.outcomes.push(outcome);
    if (command.outcomes.length > 20) command.outcomes.shift();
    updateMode('latency');
  }

  function detectEvent(obs) {
    const enemy = obs && obs.enemy || {};
    const me = obs && obs.me || {};
    let label = '';
    const skill = num(enemy.skill, 0);
    if (skill > 0 && skill !== events.enemySkill) label = 'enemy-cast';
    const hp = num(me.maxHp, 0) > 0 ? Math.round(num(me.hp, 0) / num(me.maxHp, 1) * 100) : 0;
    if (events.hp != null && hp <= events.hp - 15) label = label || 'hp-drop';
    const ehp = num(enemy.maxHp, 0) > 0 ? Math.round(num(enemy.hp, 0) / num(enemy.maxHp, 1) * 100) : 0;
    if (events.enemyHp != null && events.enemyHp > 20 && ehp <= 20) label = label || 'enemy-low';
    if (me.stiff && !events.stiff) label = label || 'stiff';
    events.enemySkill = skill;
    events.hp = hp;
    events.enemyHp = ehp;
    events.stiff = !!me.stiff;
    events.last = label;
    return label;
  }

  // ---------- 模型请求 ----------

  function request(requestId, payloadText) {
    let payload;
    try { payload = flashJson.parse(String(payloadText || '{}')); }
    catch (_) { payload = {}; }
    payload = payload && typeof payload === 'object' ? payload : {};
    payload.kind = 'pk';
    payload.requestId = String(requestId || '');
    const action = String(payload.action || '');
    const match = remember(payload);
    if (action === 'plan' && match) {
      brain.setPlan(payload.matchKey, pkBrain.heuristicPlan(match.profile, null, null), 'heuristic-local');
      command.enabled = false;
    }
    if (action === 'finish' && payload.matchKey) {
      const stats = brain.summary(payload.matchKey);
      stats.enemySoul = match ? match.enemySoulId : '';
      stats.commands = commandStats();
      stats.maskViolations = replay.violations;
      stats.policy = policySummary();
      payload.stats = stats;
      payload.summary = String(payload.summary || '') + ';enemySoul=' + stats.enemySoul + ';style=' + stats.style
        + ';dealt=' + stats.dealt + ';taken=' + stats.taken + ';dodges=' + stats.dodges
        + ';hp=' + stats.hpRatio + ';enemyHp=' + stats.enemyHpRatio;
      const meta = buildMeta(payload, stats);
      const key = String(payload.matchKey);
      replay.doneFor = key;
      flushReplay(key).then(function () { return sendMeta(meta); });
    }
    return invoke(payload).then(function (result) {
      if (result.config) applyConfig(result.config);
      if (result.policy) {
        const wrapped = pkPolicy.createPolicy(result.policy);
        if (wrapped) {
          policyState = wrapped;
          log('[PK策略] 已加载 ' + wrapped.kind + ' 策略（特征v' + wrapped.raw.featureVersion
            + '，阈值' + wrapped.threshold + '）');
        } else {
          log('[PK策略] 策略文件版本或结构不匹配，已忽略');
        }
      }
      if (result.ok && result.plan && (action === 'plan' || action === 'adjust') && payload.matchKey) {
        brain.setPlan(payload.matchKey, result.plan, result.source || 'ai');
        if (match && result.matchup) match.matchup = String(result.matchup.mySoul) + ' vs ' + String(result.matchup.enemySoul);
        // 启发式方案说明模型不可用，不开实时指挥，免得每秒两次撞失败。
        if (action === 'plan') command.enabled = deps.commander !== false && result.source !== 'heuristic';
        updateMode('plan');
        log('[PK大脑] ' + action + ' 方案=' + (result.source || 'ai') + ' 风格=' + result.plan.style
          + (result.matchup ? ' 对位=' + result.matchup.mySoul + '→' + result.matchup.enemySoul : ''));
      }
      status({
        kind: 'pk', requestId: payload.requestId, action: action,
        phase: String(result.phase || ''), attack: String(result.action && result.action.attack || ''),
        source: String(result.source || ''), style: String(result.plan && result.plan.style || ''),
        matchup: result.matchup ? String(result.matchup.mySoul) + '→' + String(result.matchup.enemySoul) : '',
        ok: !!result.ok, error: String(result.error || result.warning || '').slice(0, 100)
      });
      if (action !== 'adjust') {
        deps.callResult(payload.requestId, flashJson.stringify(result, flashJson.isEncoded(payloadText)));
      }
      return result;
    });
  }

  function policySummary() {
    const total = policyStats.picks + policyStats.fallbacks;
    return { loaded: !!policyState, mode: config.policyMode, picks: policyStats.picks,
      fallbacks: policyStats.fallbacks,
      avgConfidence: total ? Math.round(policyStats.confidence / total * 1000) / 1000 : 0 };
  }

  function commandStats() {
    return {
      sent: command.sent, applied: command.applied, stale: command.stale, failed: command.failed,
      avgMs: command.applied ? Math.round(command.totalMs / command.applied) : 0,
      promptTokens: command.promptTokens, completionTokens: command.completionTokens,
      cachedTokens: command.cachedTokens, eventSends: command.eventSends,
      modeChanges: command.modeChanges, mode: command.mode, emaMs: Math.round(command.emaMs)
    };
  }

  function slotsText(match, obs) {
    const slots = match && match.profile && Array.isArray(match.profile.slots) ? match.profile.slots : [];
    const parts = slots.filter(function (e) { return e && Array.isArray(e.skills) && e.skills.length; })
      .map(function (e) {
        const sk = e.skills[0];
        return e.slot + String(sk.name || '') + '(CD' + Math.round(Number(sk.coolTime) / 100) / 10 + 's)';
      });
    if (parts.length) return parts.join(' ');
    return (obs.readySkills || []).map(function (sk) { return sk.slot + String(sk.name || ''); }).join(' ');
  }

  function maybeCommand(obs, match) {
    const wall = nowMs();
    if (!command.enabled || command.inFlight || !match || !brain.currentPlan()) return;
    if (wall < command.backoffUntil) return;
    const event = detectEvent(obs);
    const interval = intervalForMode();
    const dueInterval = Number.isFinite(interval) && wall >= command.nextAt;
    const dueEvent = !!event && wall - command.lastSentAt >= config.commander.eventMinIntervalMs;
    if (!dueInterval && !dueEvent) return;
    command.inFlight = true;
    command.lastSentAt = wall;
    command.nextAt = wall + (Number.isFinite(interval) ? interval : config.commander.eventMinIntervalMs * 2);
    if (dueEvent && !dueInterval) command.eventSends++;
    command.seq++;
    command.sent++;
    const matchKey = String(obs.matchKey || '');
    const sentGameTime = Number(obs.now) || 0;
    const payload = {
      kind: 'pk', action: 'command', requestId: matchKey + '-cmd-' + command.seq, matchKey: matchKey,
      profileKey: match.profileKey, matchup: match.matchup, slotsText: slotsText(match, obs),
      plan: brain.currentPlan(), stateText: brain.describe(obs)
    };
    invoke(payload).then(function (result) {
      command.inFlight = false;
      if (!result.ok || !result.intent) {
        command.failed++;
        noteLatency(0, 'failed');
        if (++command.failures >= COMMAND_MAX_FAILURES) {
          command.failures = 0;
          command.backoffUntil = nowMs() + COMMAND_BACKOFF_MS;
          log('[PK指挥] 连续失败，暂停 3 秒：' + String(result.error || '').slice(0, 60));
        }
        return;
      }
      command.failures = 0;
      const usage = result.usage || {};
      command.promptTokens += Number(usage.prompt_tokens) || 0;
      command.completionTokens += Number(usage.completion_tokens) || 0;
      command.cachedTokens += Number(usage.prompt_cache_hit_tokens
        || (usage.prompt_tokens_details && usage.prompt_tokens_details.cached_tokens)) || 0;
      noteLatency(result.elapsedMs, 'ok');
      // 换场或战况已过去太久：这条指挥按旧局面做的，丢弃。
      if (brain.matchKey() !== matchKey || brain.lastNow() - sentGameTime > COMMAND_STALE_MS) {
        command.stale++;
        command.outcomes[command.outcomes.length - 1] = 'stale';
        updateMode('stale');
        return;
      }
      const intent = brain.setIntent(matchKey, result.intent, sentGameTime);
      if (!intent) { command.stale++; return; }
      command.applied++;
      command.totalMs += Number(result.elapsedMs) || 0;
      status({ kind: 'pk', requestId: payload.requestId, action: 'command', phase: 'command', ok: true,
        source: 'ai', style: intent.mode, matchup: match.matchup,
        error: intent.why + ' ' + (Number(result.elapsedMs) || 0) + 'ms' });
    }, function () {
      command.inFlight = false;
      command.failed++;
      noteLatency(0, 'failed');
    });
  }

  // ---------- 逐拍 ----------

  function tick(payloadText) {
    const encoded = flashJson.isEncoded(payloadText);
    let obs;
    try { obs = flashJson.parse(String(payloadText || '{}')); }
    catch (_) { return flashJson.stringify({ ok: false, error: 'invalid observation' }, encoded); }
    let act;
    let compactObs = null;
    let source = 'rule';
    try {
      act = brain.step(obs);
      compactObs = pkObs.compact(obs);
      const mask = pkMask.mask(compactObs);
      const mode = config.policyMode;
      if (policyState && (mode === 'bc' || mode === 'hybrid')) {
        const picked = pkPolicy.pick(policyState, compactObs, mask, mode === 'hybrid' ? policyState.threshold : 0);
        if (picked) {
          policyStats.confidence += picked.confidence;
          if (mode === 'bc' || picked.accepted) {
            act = picked.action;
            source = 'policy';
            policyStats.picks++;
          } else {
            policyStats.fallbacks++;
          }
        }
      }
      if (!pkMask.allowed(mask, act)) {
        replay.violations++;
        if (nowMs() - replay.lastViolationLogAt > 5000) {
          replay.lastViolationLogAt = nowMs();
          log('[PK掩码] 动作越权已降级：' + pkMask.rejectReason(mask, act)
            + ' 动作=' + act.moveX + ',' + act.moveY + ':' + act.attack + ':' + act.skillSlot);
        }
        act = pkMask.neutral();
        source = 'rule';
      }
    } catch (error) {
      return flashJson.stringify({ ok: false, error: String(error.message || error) }, encoded);
    }
    const match = matches[String(obs && obs.matchKey || '')];
    try { maybeCommand(obs, match); } catch (_) { command.inFlight = false; }
    if (match && compactObs) {
      const intent = brain.currentIntent();
      recordTick(compactObs, act, intent ? intent.mode : '', source);
    }
    // 实时指挥在跑时不再做 15 秒一次的中场调整，两者职责重复。
    const due = match && !match.adjusting && !command.enabled ? brain.adjustDue(obs.matchKey) : null;
    if (due) {
      match.adjusting = true;
      log('[PK大脑] 战况吃亏，请模型调整：输出' + due.windowDealt + ' 承伤' + due.windowTaken);
      request(String(obs.matchKey) + '-adjust-' + due.adjustments, flashJson.stringify({
        action: 'adjust', matchKey: obs.matchKey, profileKey: match.profileKey, profile: match.profile,
        enemySoulId: match.enemySoulId, plan: brain.currentPlan(), summary: due
      }, false)).then(function () { match.adjusting = false; }, function () { match.adjusting = false; });
    }
    return flashJson.stringify({ ok: true, action: act }, encoded);
  }

  function stats() {
    return {
      command: commandStats(),
      replay: { rows: replay.rows, metas: replay.metas, violations: replay.violations, enabled: config.replay.enabled },
      policy: policySummary(),
      config: { commander: config.commander, replay: config.replay, policyMode: config.policyMode }
    };
  }

  return { request: request, tick: tick, brain: brain, commandStats: commandStats,
    stats: stats, applyConfig: applyConfig, flushReplay: flushReplay, config: function () { return config; } };
}

module.exports = { createPKAgentBridge: createPKAgentBridge, DEFAULT_CONFIG: DEFAULT_CONFIG, hashKey: hashKey };
