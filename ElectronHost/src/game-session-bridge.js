'use strict';

const http = require('http');
const https = require('https');
const path = require('path');
const { createLocalKnowledgeStore } = require('./local-knowledge');
const pkBrain = require('./pk-brain');

const PREFIX = '/www_sjsj/myt/launcher';
const ROUTE = PREFIX + '/session';
const CHAT_ROUTE = PREFIX + '/agent/chat';
const KNOWLEDGE_RESOLVE_ROUTE = PREFIX + '/knowledge/resolve';
const KNOWLEDGE_LEARN_ROUTE = PREFIX + '/knowledge/learn';
const PK_DECISION_ROUTE = PREFIX + '/pk/decision';
const BODY_LIMIT = 64 * 1024;
const RESPONSE_LIMIT = 512 * 1024;
// 单次模型尝试上限。整条链路（含重试）必须严格落在客户端等待预算之内，
// 否则最坏情况会在客户端已经放弃之后才出结果，那一次重试就白花钱。
//   客户端答题预算 24s（game-preload.js）
//   服务端最坏 = 3 × 6s + 退避 0.4 + 0.9 = 19.3s，留 ≈4.7s 给 IPC/TLS 开销
const MODEL_ATTEMPT_TIMEOUT_MS = 6000;
// 答题只需要一段约 60~100 字的 JSON；700 会让模型倾向多写思考过程，
// 实测输出 token 从 ~60 降到写出更短回复 → 更快返回。
const JSON_MAX_TOKENS = 400;
// 多开时每个窗口都可能同时答题，串行化太慢、并发过高会触发 429。
const MAX_ACTIVE_MODEL_CALLS = 8;
// 429 是"额度/速率"限制，并发重试只会继续撞限。命中 429 后，
// 后续模型调用先排队等待这段时间，再放行（多开时尤其重要）。
const RATE_LIMIT_COOLDOWN_MS = 1500;
let rateLimitedUntil = 0;
let rateLimitQueue = Promise.resolve();

function waitForRateLimit() {
  const wait = rateLimitedUntil - Date.now();
  if (wait <= 0) return Promise.resolve();
  return new Promise(function (resolve) { setTimeout(resolve, Math.min(wait, 8000)); });
}
let activeModelCalls = 0;
// 实时指挥每个窗口每秒 2 次：复用 TCP/TLS 连接，省掉每次约 100~300ms 的握手。
const keepAliveAgents = {
  'http:': new http.Agent({ keepAlive: true, maxSockets: 16 }),
  'https:': new https.Agent({ keepAlive: true, maxSockets: 16 })
};
// 实时指挥最多占用的模型并发，给开局分析/答题留出余量。
const MAX_COMMAND_CALLS = 6;
let activeCommandCalls = 0;
const AGENTS = {
  pk: '你是《神将世界》PK对战专家。根据玩家提供的角色、技能、对手和战况，给出简洁、可执行的策略建议；不确定时明确说明，不虚构游戏数据。',
  quiz: '你是《神将世界》煮酒答题专家，熟悉游戏内设定与常见的历史、文学、百科常识，能从四个选项中选出唯一正确答案。',
  dungeon: '你是《神将世界》高难度副本专家。根据副本、队伍和战况给出安全、分步骤的通关建议；不确定的机制要标明需要验证。'
};

// 煮酒答题专用解题提示词：仅在本地向量库未命中、调用模型时作为 system 消息。
// 与 AGENTS.quiz（通用 chat 角色）分开，避免把解题协议带到自由对话里。
// 2026-11-30 由 1046 字精简到 530 字：实测（test/ab-prompt.js）输出从 ~84 字降到 ~69 字、
// 正确率不变（10/10），延迟差异在噪声内；主要收益是更稳定地直接输出 JSON、少写思考过程。
const QUIZ_SOLVER_PROMPT = [
  '你是《神将世界》「煮酒答题」单选题答题器。从 4 个选项中选出唯一正确答案，只输出 JSON。',
  '',
  '## 题目范围',
  '游戏设定（武魂/技能/副本/道具/玩法）、三国及中国历史文学、传统文化、生活百科、简单数理逻辑。选项中恰有 1 个正确。',
  '',
  '## 判断要点',
  '- 先看否定词（不正确/不是/除了）与限定词（最早/唯一/全部/都），题干问"错"的别选对的。',
  '- 能用常识直接排除的先排除；年号、人物、名句作者易被张冠李戴。',
  '- 游戏专有名词按游戏内设定判断，不与现实硬套；题外知识一律不编。',
  '- 四个都拿不准时，选表述最严谨、与题干最贴合的一项。',
  '',
  '## 输出（最高优先级）',
  '只输出一个 JSON，不含 Markdown、代码块、解释或思考过程：',
  '{"answerIndex":2,"confidence":0.9,"reason":"不超过40字的依据"}',
  '- answerIndex：整数 1-4，必须落在给定选项范围内。',
  '- confidence：0-1。依据充分 0.85+，有把握但有不确定性 0.5-0.84，靠猜 0.5 以下。',
  '- reason：一句话说明依据即可，不要逐项分析。',
  '- 不确定也必须给出 1-4 的序号，禁止 null、空值或拒绝作答。'
].join('\n');

const HIDE_PROMPT = '你是《神将世界》躲猫猫谜题分析助手。根据每日提示词推断可能答案，简洁作答；若线索不足，返回空答案并降低置信度。';

function reply(res, status, value) {
  if (res.writableEnded || res.destroyed) return;
  const body = Buffer.from(JSON.stringify(value));
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': body.length,
    'cache-control': 'no-store'
  });
  res.end(body);
}

function agentLog(options, event, fields) {
  try {
    if (options && typeof options.log === 'function') options.log(event, fields || {});
  } catch (_) { /* diagnostic logging must never affect game flow */ }
}

function modelEndpoint(baseUrl) {
  const value = String(baseUrl || '').replace(/\/+$/, '');
  const full = /\/chat\/completions$/i.test(value) ? value : value + '/chat/completions';
  const u = new URL(full);
  if (u.protocol !== 'https:' && u.protocol !== 'http:') throw new Error('模型地址只支持 HTTP(S)');
  if (u.username || u.password) throw new Error('模型地址不能包含账号密码');
  return u;
}

function callModel(model, messages, options, trace) {
  // 单次请求失败后是否值得重试。
  // 实测（test/bench-quiz.js）：SenseNova 在并发/连续请求下会偶发
  //   429 inference exceeds tpm/rpm limit  → 退避后重试即可成功
  //   Client network socket disconnected before secure TLS connection → 瞬时抖动，重试即可
  // 4xx（除 429）属于请求本身有问题，重试无意义。
  const RETRYABLE_STATUS = [429, 502, 503, 504];
  const RETRYABLE_CODES = ['ECONNRESET', 'EPIPE', 'ECONNREFUSED', 'ETIMEDOUT', 'EAI_AGAIN',
    'ENOTFOUND', 'EPROTO', 'ERR_SSL_WRONG_VERSION_NUMBER'];
  const RETRY_DELAYS_MS = [400, 900];

  function delay(ms, done) { setTimeout(done, ms); }

  function attempt(tryIndex) {
    // 所有模型调用串过 429 冷却闸门；正常情况立即返回。
    rateLimitQueue = rateLimitQueue.then(waitForRateLimit, waitForRateLimit);
    return rateLimitQueue.then(function () { return new Promise(function (resolve) {
      const startedAt = Date.now();
      const quiet = !!(trace && trace.quiet);
      if (!quiet) agentLog(options, 'model.start', {
        requestId: trace && trace.requestId || '',
        kind: trace && trace.kind || '',
        provider: model && model.provider || '',
        model: model && model.model || '',
        tryIndex: tryIndex,
        messageCount: messages.length,
        promptChars: messages.reduce(function (sum, item) { return sum + String(item.content || '').length; }, 0)
      });
      let endpoint;
      try { endpoint = modelEndpoint(model.baseUrl); }
      catch (error) {
        agentLog(options, 'model.endpoint-error', { requestId: trace && trace.requestId || '', error: error.message });
        resolve({ status: 400, body: { error: error.message } });
        return;
      }

      function retryOrFail(status, body, reason) {
        if (tryIndex < RETRY_DELAYS_MS.length && !(trace && trace.noRetry)) {
          agentLog(options, 'model.retry', {
            requestId: trace && trace.requestId || '', tryIndex: tryIndex, reason: reason,
            waitMs: RETRY_DELAYS_MS[tryIndex], elapsedMs: Date.now() - startedAt
          });
          delay(RETRY_DELAYS_MS[tryIndex], function () { attempt(tryIndex + 1).then(resolve); });
          return;
        }
        resolve({ status: status, body: body });
      }

      const body = Buffer.from(JSON.stringify({
        model: model.model,
        messages: messages,
        temperature: 0.2,
        max_tokens: trace && trace.maxTokens || JSON_MAX_TOKENS
      }));
      const transport = endpoint.protocol === 'https:' ? https : http;
      const headers = {
        'content-type': 'application/json',
        'content-length': body.length,
        'accept': 'application/json'
      };
      if (model.apiKey) headers.authorization = 'Bearer ' + model.apiKey;

      let settled = false;
      function fail(status, payload, reason, retryable) {
        if (settled) return;
        settled = true;
        if (retryable) retryOrFail(status, payload, reason);
        else resolve({ status: status, body: payload });
      }

      const request = transport.request(endpoint, { method: 'POST', headers: headers,
        agent: keepAliveAgents[endpoint.protocol] }, function (response) {
        let size = 0;
        const chunks = [];
        response.on('data', function (chunk) {
          size += chunk.length;
          if (size > RESPONSE_LIMIT) {
            request.destroy();
            agentLog(options, 'model.response-too-large', { requestId: trace && trace.requestId || '' });
            fail(502, { error: '模型响应过大' }, 'response-too-large', false);
          } else chunks.push(chunk);
        });
        response.on('end', function () {
          if (settled || size > RESPONSE_LIMIT) return;
          const httpStatus = response.statusCode;
          let data;
          try { data = JSON.parse(Buffer.concat(chunks).toString('utf8')); }
          catch (_) {
            agentLog(options, 'model.invalid-json', {
              requestId: trace && trace.requestId || '',
              httpStatus: httpStatus,
              elapsedMs: Date.now() - startedAt
            });
            fail(502, { error: '模型返回了无效 JSON' }, 'invalid-json', httpStatus >= 500);
            return;
          }
          if (httpStatus < 200 || httpStatus >= 300) {
            agentLog(options, 'model.http-error', {
              requestId: trace && trace.requestId || '',
              httpStatus: httpStatus,
              elapsedMs: Date.now() - startedAt
            });
            if (httpStatus === 429) rateLimitedUntil = Date.now() + RATE_LIMIT_COOLDOWN_MS;
            fail(502, { error: '模型服务返回 HTTP ' + httpStatus }, 'http-' + httpStatus,
              RETRYABLE_STATUS.indexOf(httpStatus) >= 0);
            return;
          }
          const answer = data && data.choices && data.choices[0]
            && data.choices[0].message && data.choices[0].message.content;
          if (typeof answer !== 'string') {
            agentLog(options, 'model.no-answer', {
              requestId: trace && trace.requestId || '',
              httpStatus: httpStatus,
              elapsedMs: Date.now() - startedAt
            });
            fail(502, { error: '模型响应中没有答案内容' }, 'no-answer', false);
            return;
          }
          if (settled) return;
          settled = true;
          if (!quiet) agentLog(options, 'model.complete', {
            requestId: trace && trace.requestId || '',
            httpStatus: httpStatus,
            elapsedMs: Date.now() - startedAt,
            answerChars: answer.length,
            usage: data.usage || null
          });
          resolve({ status: 200, body: { answer: answer.slice(0, 12000), usage: data.usage || null,
            elapsedMs: Date.now() - startedAt } });
        });
        response.on('error', function () {
          agentLog(options, 'model.response-error', {
            requestId: trace && trace.requestId || '',
            elapsedMs: Date.now() - startedAt
          });
          fail(502, { error: '读取模型响应失败' }, 'response-error', true);
        });
      });
      // 单次尝试上限。整条链路（含重试）必须留在客户端的等待预算之内，
      // 所以单次不要给太大：超时就重试比死等一次更容易拿到结果。
      request.setTimeout(trace && trace.timeoutMs || MODEL_ATTEMPT_TIMEOUT_MS, function () { request.destroy(new Error('timeout')); });
      request.on('error', function (error) {
        const code = String(error && (error.code || error.message) || 'network error');
        agentLog(options, 'model.connection-error', {
          requestId: trace && trace.requestId || '',
          elapsedMs: Date.now() - startedAt,
          error: code.slice(0, 120)
        });
        const retryable = code === 'timeout' || RETRYABLE_CODES.indexOf(code) >= 0
          || /socket disconnected|ECONNRESET|SSL/i.test(code);
        fail(502, { error: '模型连接失败：' + (error.message || '网络错误') }, code, retryable);
      });
      request.end(body);
    }); });
  }

  return attempt(0);
}

function readBody(req, res, callback) {
  let size = 0;
  const chunks = [];
  req.on('data', function (chunk) {
    size += chunk.length;
    if (size <= BODY_LIMIT) chunks.push(chunk);
  });
  req.on('error', function () { reply(res, 400, { error: '请求读取失败' }); });
  req.on('end', function () {
    if (size > BODY_LIMIT) return reply(res, 413, { error: '请求内容过大' });
    let value;
    try { value = JSON.parse(Buffer.concat(chunks).toString('utf8')); }
    catch (_) { return reply(res, 400, { error: '无效 JSON' }); }
    callback(value);
  });
}

function gameOriginAllowed(req) {
  const origin = String(req.headers && req.headers.origin || '');
  return /^https?:\/\/(sjsj-client\.wanwan4399\.com|sjsj\.4399\.com)$/i.test(origin);
}

// 随程序发布的武魂/星魂知识库（种子数据）；PK 首次用到某个向量库目录时检查一次是否需要导入
// （主进程启动时也会导入一次，这里兜住运行中切换向量库目录的情况）。
// 注意：这是随程序发布的种子文件，不是运行时向量库（运行时库为 dati-knowledge.json / pk-knowledge.json）。
const GAME_DATA_FILE = path.join(__dirname, '..', 'data', 'game-data.json');
const BUNDLED_KNOWLEDGE_DIR = path.join(__dirname, '..', 'data', 'vector-db');
const seededStores = new Set();

function getKnowledgeStore(settings, options, withGameData) {
  const dir = settings && String(settings.vectorStorePath || '').trim();
  if (!dir) throw new Error('向量库目录未配置');
  const store = createLocalKnowledgeStore(dir);
  const sourceFile = options && options.gameDataFile || GAME_DATA_FILE;
  if (withGameData && !seededStores.has(dir + '|' + sourceFile)) {
    seededStores.add(dir + '|' + sourceFile);
    try {
      // 使用新的 importGameDataAll 方法导入到所有知识库
      const results = store.importGameDataAll(sourceFile);
      for (const [feature, result] of Object.entries(results)) {
        if (result.imported || result.error) agentLog(options, 'knowledge.game-data', { feature: feature, ...result });
      }
    } catch (error) {
      agentLog(options, 'knowledge.game-data', { imported: false, error: String(error.message || error) });
    }
  }
  return store;
}

function sessionPayload(port, settings) {
  const model = settings && settings.model ? settings.model : null;
  return {
    ok: true,
    service: 'maiyatang-game-session',
    port: Number(port) || 0,
    agents: { pk: true, quiz: true, dungeon: true },
    answerer: { aiAssist: true }, // AI assist is always enabled if model is configured
    model: model && model.baseUrl ? {
      id: model.id, name: model.name, provider: model.provider, model: model.model
    } : null
  };
}

// 把底层错误翻成能直接指导操作的中文，避免日志里只有 "timeout"/"HTTP 429"。
function describeModelError(raw) {
  const text = String(raw || '');
  if (/timeout|ETIMEDOUT|ESOCKETTIMEDOUT/i.test(text)) return '模型响应超时（已自动重试仍失败），可用更快的模型或稍后再试';
  if (/HTTP 429/.test(text)) return '模型服务限流（429），已自动重试仍失败，请降低并发或稍后再试';
  if (/HTTP 401|HTTP 403/.test(text)) return '模型鉴权失败（401/403），请检查设置里的 API Key';
  if (/HTTP 404/.test(text)) return '模型不存在（404），请检查模型 ID 是否填写正确';
  if (/HTTP 5\d\d/.test(text)) return '模型服务端故障（' + text.replace(/[^0-9]/g, '') + '），请稍后再试';
  if (/ECONNRESET|EPIPE|socket disconnected|SSL/i.test(text)) return '模型服务连接被中断，请检查网络或代理';
  if (/ENOTFOUND|EAI_AGAIN/.test(text)) return '无法解析模型地址，请检查网络 DNS';
  if (!text) return 'AI 暂不可用';
  return text;
}

function parseModelJson(answer) {
  const text = String(answer || '').trim();
  const start = text.indexOf('{');
  const end = text.lastIndexOf('}');
  if (start < 0 || end <= start) return null;
  try { return JSON.parse(text.slice(start, end + 1)); } catch (_) { return null; }
}

function resolveKnowledge(input, settings, modelProvider, options) {
  const kind = String(input && input.kind || '');
  const requestId = String(input && input.requestId || '').slice(0, 100);
  if (kind !== 'quiz' && kind !== 'hide') {
    return Promise.resolve({ status: 400, body: { ok: false, requestId: requestId, error: 'kind must be quiz or hide' } });
  }
  const choices = Array.isArray(input.choices)
    ? input.choices.slice(0, 4).map(function (v) { return String(v || '').slice(0, 500); })
    : [];
  const query = kind === 'quiz'
    ? String(input.question || '') + '\n' + choices.join('\n')
    : String(input.clue || input.hint || '');
  if (!query.trim()) return Promise.resolve({ status: 400, body: { ok: false, requestId: requestId, error: 'question/clue required' } });

  agentLog(options, 'knowledge.resolve.start', {
    requestId: requestId,
    kind: kind,
    questionId: Number(input.questionId) || 0,
    hideId: Number(input.hideId) || 0,
    type: Number(input.type) || 0,
    queryChars: query.length,
    choices: choices.length
  });

  let store;
  try { store = getKnowledgeStore(settings, options); }
  catch (error) {
    agentLog(options, 'knowledge.store-error', {
      requestId: requestId, kind: kind, error: String(error.message || error).slice(0, 120)
    });
    return Promise.resolve({ status: 500, body: { ok: false, requestId: requestId, error: error.message } });
  }
  let local = store.search(kind, query);
  // 发行包内的只读知识库兜底：本地向量库没有对应记录时仍可离线答题。
  if (!local) {
    try {
      const bundledStore = createLocalKnowledgeStore(options && options.bundledKnowledgeDir || BUNDLED_KNOWLEDGE_DIR);
      local = bundledStore.search(kind, query);
    } catch (_) { /* bundled seed is optional in development */ }
  }
  if (local) {
    agentLog(options, 'knowledge.local-hit', {
      requestId: requestId, kind: kind, score: local.score,
      answerIndex: Number(local.answerIndex) || 0, recordCount: store.status().count
    });
    return Promise.resolve({ status: 200, body: Object.assign({ ok: true, source: 'local' }, local) });
  }
  agentLog(options, 'knowledge.local-miss', {
    requestId: requestId, kind: kind, recordCount: store.status().count
  });
  // Resolve credentials only after local search misses and an AI call is needed.
  const model = typeof modelProvider === 'function' ? modelProvider() : modelProvider;
  if (!model || !model.model || !model.baseUrl) {
    agentLog(options, 'knowledge.no-model', { requestId: requestId, kind: kind });
    return Promise.resolve({ status: 200, body: { ok: false, requestId: requestId, source: 'none', error: '尚未配置启用模型' } });
  }
  if (activeModelCalls >= MAX_ACTIVE_MODEL_CALLS) {
    agentLog(options, 'knowledge.model-busy', { requestId: requestId, kind: kind });
    return Promise.resolve({ status: 429, body: { ok: false, requestId: requestId, source: 'ai', error: 'AI 请求繁忙，请稍后重试' } });
  }

  let prompt;
  let system;
  if (kind === 'quiz') {
    system = QUIZ_SOLVER_PROMPT;
    prompt = JSON.stringify({
      question: String(input.question || '').slice(0, 1500),
      choices: choices
    });
  } else {
    system = HIDE_PROMPT + ' 必须严格返回 JSON：{"answerText":"","confidence":0.0,"reason":""}。';
    prompt = JSON.stringify({
      clue: String(input.clue || input.hint || '').slice(0, 1500),
      type: Number(input.type) || 0,
      serverHintId: Number(input.info) || 0
    });
  }
  activeModelCalls++;
  return callModel(model, [
    { role: 'system', content: system },
    { role: 'user', content: prompt }
  ], options, { requestId: requestId, kind: kind }).then(function (result) {
    if (result.status !== 200) {
      agentLog(options, 'knowledge.ai-error', {
        requestId: requestId, kind: kind, error: String(result.body.error || 'AI error').slice(0, 120)
      });
      return {
        status: 200,
        body: {
          ok: false, requestId: requestId, source: 'ai',
          error: describeModelError(result.body && result.body.error)
        }
      };
    }
    const parsed = parseModelJson(result.body.answer);
    if (!parsed) {
      agentLog(options, 'knowledge.ai-unparseable', { requestId: requestId, kind: kind });
      return { status: 200, body: { ok: false, requestId: requestId, source: 'ai', error: 'AI 返回格式无法识别' } };
    }
    if (kind === 'quiz') {
      const answerIndex = Number(parsed.answerIndex);
      if (!Number.isInteger(answerIndex) || answerIndex < 1 || answerIndex > choices.length) {
        agentLog(options, 'knowledge.ai-invalid-choice', {
          requestId: requestId, kind: kind, answerIndex: answerIndex, choiceCount: choices.length
        });
        return { status: 200, body: { ok: false, requestId: requestId, source: 'ai', error: 'AI 未给出有效选项' } };
      }
      agentLog(options, 'knowledge.ai-answer', {
        requestId: requestId, kind: kind, answerIndex: answerIndex,
        confidence: Math.max(0, Math.min(1, Number(parsed.confidence) || 0))
      });
      return {
        status: 200,
        body: {
          ok: true,
          source: 'ai',
          answerIndex: answerIndex,
          answerText: choices[answerIndex - 1],
          confidence: Math.max(0, Math.min(1, Number(parsed.confidence) || 0)),
          reason: String(parsed.reason || '').slice(0, 500)
        }
      };
    }
    const answerText = String(parsed.answerText || '').trim().slice(0, 1000);
    if (!answerText) {
      agentLog(options, 'knowledge.ai-empty-hide-answer', { requestId: requestId, kind: kind });
      return { status: 200, body: { ok: false, requestId: requestId, source: 'ai', error: 'AI 未能推断躲猫猫答案' } };
    }
    agentLog(options, 'knowledge.ai-hide-answer', {
      requestId: requestId, kind: kind,
      confidence: Math.max(0, Math.min(1, Number(parsed.confidence) || 0))
    });
    return {
      status: 200,
      body: {
        ok: true,
        source: 'ai',
        answerText: answerText,
        confidence: Math.max(0, Math.min(1, Number(parsed.confidence) || 0)),
        reason: String(parsed.reason || '').slice(0, 500)
      }
    };
  }).then(function (result) {
    activeModelCalls = Math.max(0, activeModelCalls - 1);
    return result;
  }, function () {
    activeModelCalls = Math.max(0, activeModelCalls - 1);
    return { status: 502, body: { ok: false, requestId: requestId, source: 'ai', error: 'AI 服务暂不可用' } };
  });
}

function pkProfileKey(input) {
  return String(input && input.profileKey || '').trim().slice(0, 180);
}

function callPKModel(model, system, prompt, options, requestId, phase, limits) {
  if (!model || !model.model || !model.baseUrl) {
    return Promise.resolve({ ok: false, error: '没有启用可用的 AI 模型' });
  }
  if (activeModelCalls >= MAX_ACTIVE_MODEL_CALLS) {
    return Promise.resolve({ ok: false, error: 'AI 请求繁忙，请稍后重试' });
  }
  activeModelCalls++;
  return callModel(model, [
    { role: 'system', content: system },
    { role: 'user', content: prompt }
  ], options, Object.assign({ requestId: requestId, kind: 'pk-' + phase }, limits || {})).then(function (result) {
    activeModelCalls = Math.max(0, activeModelCalls - 1);
    if (result.status !== 200) return { ok: false, error: result.body.error || 'AI 调用失败' };
    const parsed = parseModelJson(result.body.answer);
    if (!parsed) return { ok: false, error: 'AI 返回格式无法识别' };
    return { ok: true, parsed: parsed, usage: result.body.usage || null, elapsedMs: result.body.elapsedMs || 0 };
  }, function () {
    activeModelCalls = Math.max(0, activeModelCalls - 1);
    return { ok: false, error: 'AI 服务暂不可用' };
  });
}

// 实时指挥的系统提示。对位和方案放在 system 里、同一场内不变，
// 便于服务商的前缀缓存命中；每次只有 user 里的战况在变。
const PK_COMMAND_PROMPT = [
  '你是《神将世界》校场 1V1 的实时指挥。本地执行器每 100ms 自动走位、普攻、躲技能，',
  '你每 0.5 秒看一次战况，只决定接下来几秒的战术意图。只输出一个 JSON，不要解释：',
  '{"mode":"press|kite|bait|burst|retreat","range":60,"next":[2,1],"avoid":["敌方技能名"],"ttl":2000,"why":"10字内"}',
  'press=贴身压制；kite=保持 range 距离远程消耗；bait=站在敌方技能范围外引它出手再反打；',
  'burst=敌方残血或硬直时交技能爆发；retreat=我方劣势时拉开保命。',
  'next 是接下来优先用的技能槽（只能用战况里“可用技能”的槽位号）；avoid 是需要额外躲的敌方技能；',
  'ttl 为意图有效毫秒(800-4000)。战况不变时沿用上一个意图。'
].join('\n');

function dispatchPKCommand(input, options) {
  const requestId = String(input.requestId || '').slice(0, 100);
  const stateText = String(input.stateText || '').slice(0, 1500);
  if (!stateText.trim()) return Promise.resolve({ ok: false, error: 'stateText required' });
  if (activeCommandCalls >= MAX_COMMAND_CALLS) return Promise.resolve({ ok: false, error: 'AI 请求繁忙，请稍后重试' });
  const plan = pkBrain.normalizePlan(input.plan, null);
  const system = PK_COMMAND_PROMPT
    + '\n对位：' + String(input.matchup || '未知').slice(0, 60)
    + '\n我方技能槽：' + String(input.slotsText || '').slice(0, 300)
    + '\n赛前方案：' + JSON.stringify({ style: plan.style, preferredRange: plan.preferredRange,
      combos: plan.combos, escapeSlots: plan.escapeSlots, threats: plan.threats, notes: plan.notes });
  activeCommandCalls++;
  // 过期的指挥没有价值：单次 3 秒超时、不重试，失败就等下一次。
  return callPKModel(options.getModel(), system, stateText, options, requestId, 'command',
    { maxTokens: 80, timeoutMs: 3000, noRetry: true, quiet: true }).then(function (result) {
    activeCommandCalls = Math.max(0, activeCommandCalls - 1);
    if (!result.ok) return result;
    const intent = pkBrain.normalizeIntent(result.parsed);
    if (!intent) return { ok: false, error: 'AI 意图超出白名单' };
    return { ok: true, phase: 'command', source: 'ai', intent: intent,
      elapsedMs: result.elapsedMs, usage: result.usage };
  });
}

function dispatchPKDecision(input, options) {
  input = input && typeof input === 'object' ? input : {};
  const action = String(input.action || '');
  const requestId = String(input.requestId || '').slice(0, 100);
  if (action === 'command') return dispatchPKCommand(input, options);
  const profileKey = pkProfileKey(input);
  const settings = options.getSettings();
  let store;
  try { store = getKnowledgeStore(settings, options, true); }
  catch (error) {
    agentLog(options, 'pk.store-error', { requestId: requestId, action: action, error: String(error.message || error) });
    return Promise.resolve({ ok: false, error: 'PK 向量库不可用' });
  }

  if (action === 'finish') {
    try {
      const saved = store.learn({
        kind: 'pk_memory',
        profileKey: profileKey,
        outcome: String(input.outcome || 'unknown'),
        summary: String(input.summary || '').slice(0, 3000),
        stats: input.stats,
        actions: Array.isArray(input.actions) ? input.actions.slice(0, 80) : []
      });
      agentLog(options, 'pk.experience.saved', {
        requestId: requestId, profileKey: profileKey, outcome: String(input.outcome || 'unknown'),
        recordCount: saved.count
      });
      return Promise.resolve({ ok: true, phase: 'finish', recordCount: saved.count });
    } catch (error) {
      agentLog(options, 'pk.experience.error', { requestId: requestId, error: String(error.message || error) });
      return Promise.resolve({ ok: false, error: 'PK 经验保存失败' });
    }
  }

  if (action === 'plan' || action === 'adjust') {
    const profile = input.profile && typeof input.profile === 'object' ? input.profile : {};
    const mySoulId = String(input.mySoulId || profile.soulId || '');
    const enemySoulId = String(input.enemySoulId || (profile.enemy && profile.enemy.soulId) || '');
    const mySoul = store.getSoul(mySoulId);
    const enemySoul = store.getSoul(enemySoulId);
    const memories = store.recentPKMemories(profileKey, 3);
    const fallback = pkBrain.heuristicPlan(profile, mySoul, enemySoul);
    const matchup = {
      mySoul: mySoul ? mySoul.name : mySoulId, enemySoul: enemySoul ? enemySoul.name : enemySoulId,
      knowledge: !!(mySoul && enemySoul)
    };
    const pkClientConfig = settings && settings.pk ? settings.pk : undefined;
    if (action === 'plan') {
      // 同一对位（我方武魂+技能配置+敌方武魂）有缓存方案就直接用；用这套方案连输两场则重新分析。
      const cached = store.findPKProfile(profileKey);
      const lossesSince = cached ? memories.filter(function (m) {
        return m.outcome === 'loss' && Number(m.learnedAt) > Number(cached.learnedAt);
      }).length : 0;
      if (cached && cached.plan && lossesSince < 2) {
        agentLog(options, 'pk.plan.local-hit', { requestId: requestId, profileKey: profileKey });
        return Promise.resolve({ ok: true, phase: 'plan', source: 'local', profileKey: profileKey,
          matchup: matchup, plan: pkBrain.normalizePlan(cached.plan, profile), config: pkClientConfig });
      }
      agentLog(options, 'pk.plan.local-miss', {
        requestId: requestId, profileKey: profileKey, replanAfterLosses: lossesSince,
        mySoulKnown: !!mySoul, enemySoulKnown: !!enemySoul
      });
    }
    const system = AGENTS.pk + ' 你是校场 1V1 对位分析师和打法规划器。'
      + '先根据知识库分析我方武魂与敌方武魂的技能（范围、CD、控制、位移、爆发），再给出一套可执行的打法。'
      + '严格只输出一个 JSON，不要解释：'
      + '{"style":"aggressive|balanced|kite|counter","preferredRange":60,"opener":[1,3],'
      + '"combos":[{"name":"","slots":[2,4],"when":"opener|punish|burst|any"}],"pokeSlots":[],"escapeSlots":[],'
      + '"finisherSlots":[],"prioritySlots":[],"normalHitsBeforeSkill":2,"kjRange":120,"retreatHpBelow":0.3,'
      + '"burstEnemyHpBelow":0.35,"reactionMs":200,"threats":[{"name":"敌方技能名","reaction":"dodge|retreat|interrupt|ignore"}],'
      + '"notes":"一句话打法要点"}。'
      + '槽位只能用 mySlots 里真实存在的 1-6 号；J 是普攻、K+J 是远距普攻，不占槽位。'
      + 'threats 只写知识库里敌方确实存在的技能名。style: aggressive=贴身压制, balanced=近身打完技能循环, '
      + 'kite=保持 preferredRange 远程消耗, counter=站在对方技能范围外等它出手后反打。'
      + (action === 'adjust' ? '这是战斗中的调整：参考 battle 里的输出/承伤和主要伤害来源，修改当前方案中吃亏的部分。' : '')
      + '参考 recentExperience 里同一对位的胜负，输过的打法要换思路。';
    const mySlots = (Array.isArray(profile.slots) ? profile.slots : []).filter(function (entry) {
      return entry && Array.isArray(entry.skills) && entry.skills.length;
    }).map(function (entry) {
      const sk = entry.skills[0];
      return { slot: entry.slot, name: sk.name, cdMs: sk.coolTime, mp: sk.consumeMP,
        rangeX: sk.rangeX, rangeY: sk.rangeY, rangeR: sk.rangeR, charge: sk.type === 4 };
    });
    const prompt = JSON.stringify({
      me: { soul: matchup.mySoul, level: profile.level, stats: profile.stats || {}, mySlots: mySlots,
        knowledge: mySoul ? String(mySoul.text).slice(0, 2500) : '知识库无此武魂' },
      enemy: { soul: matchup.enemySoul, level: profile.enemy && profile.enemy.level,
        knowledge: enemySoul ? String(enemySoul.text).slice(0, 2500) : '知识库无此武魂' },
      currentPlan: action === 'adjust' ? (input.plan || {}) : undefined,
      battle: action === 'adjust' ? (input.summary || {}) : undefined,
      recentExperience: memories.map(function (m) { return { outcome: m.outcome, summary: m.summary, stats: m.stats }; })
    });
    return callPKModel(options.getModel(), system, prompt, options, requestId, action,
      { maxTokens: 900, timeoutMs: 10000 }).then(function (result) {
      if (!result.ok) {
        agentLog(options, 'pk.plan.heuristic', { requestId: requestId, profileKey: profileKey, error: result.error });
        // 模型不可用时开局仍给出基于知识库的启发式方案；调整失败则保持现有方案。
        if (action === 'adjust') return result;
        return { ok: true, phase: 'plan', source: 'heuristic', profileKey: profileKey, matchup: matchup,
          plan: fallback, warning: result.error, config: pkClientConfig };
      }
      const plan = pkBrain.normalizePlan(Object.assign({}, action === 'adjust' ? input.plan : fallback, result.parsed), profile);
      if (action === 'plan') {
        try {
          const saved = store.learn({
            kind: 'pk_profile', profileKey: profileKey, profileText: String(input.profileText || '').slice(0, 12000),
            profile: profile, plan: plan
          });
          agentLog(options, 'pk.plan.saved', { requestId: requestId, profileKey: profileKey, recordCount: saved.count });
        } catch (error) {
          agentLog(options, 'pk.plan.save-error', { requestId: requestId, error: String(error.message || error) });
        }
      }
      agentLog(options, 'pk.' + action + '.ready', { requestId: requestId, profileKey: profileKey, style: plan.style });
      return { ok: true, phase: action, source: 'ai', profileKey: profileKey, matchup: matchup,
        plan: plan, config: pkClientConfig };
    });
  }

  if (action === 'act') {
    const state = input.state && typeof input.state === 'object' ? input.state : {};
    const stateText = JSON.stringify(state);
    if (stateText.length > 10000) return Promise.resolve({ ok: false, error: 'PK 状态快照过大' });
    const memories = store.recentPKMemories(profileKey, 3);
    const system = AGENTS.pk + ' 你是实时 PK 决策器。严格只输出 JSON：'
      + '{"moveX":-1,"moveY":0,"attack":"j","skillSlot":0,"holdMs":120,"confidence":0.0,"reason":""}。'
      + 'moveX/moveY 只能是-1/0/1；attack 只能是 j、kj、skill、wait；skillSlot 仅1-6，非skill时为0；'
      + 'holdMs限制50-300。依据地图网格、碰撞区域、双方状态和缓存连招方案做保守决策，信息不足时 wait。';
    const prompt = JSON.stringify({
      profileKey: profileKey,
      plan: input.plan || {},
      state: state,
      recentExperience: memories
    });
    return callPKModel(options.getModel(), system, prompt, options, requestId, 'act').then(function (result) {
      if (!result.ok) return result;
      const a = result.parsed || {};
      const moveX = Number(a.moveX), moveY = Number(a.moveY);
      const attack = String(a.attack || '');
      const slot = Number(a.skillSlot) || 0;
      if (![ -1, 0, 1 ].includes(moveX) || ![ -1, 0, 1 ].includes(moveY)
        || ['j', 'kj', 'skill', 'wait'].indexOf(attack) < 0
        || (attack === 'skill' && (!Number.isInteger(slot) || slot < 1 || slot > 6))) {
        agentLog(options, 'pk.action.invalid', { requestId: requestId });
        return { ok: false, error: 'AI 动作超出安全白名单' };
      }
      const actionResult = {
        moveX: moveX, moveY: moveY, attack: attack,
        skillSlot: attack === 'skill' ? slot : 0,
        holdMs: Math.max(50, Math.min(300, Number(a.holdMs) || 120)),
        confidence: Math.max(0, Math.min(1, Number(a.confidence) || 0)),
        reason: String(a.reason || '').slice(0, 200)
      };
      agentLog(options, 'pk.action.valid', {
        requestId: requestId, attack: actionResult.attack,
        slot: actionResult.skillSlot, moveX: moveX, moveY: moveY
      });
      return { ok: true, phase: 'act', source: 'ai', action: actionResult };
    });
  }

  return Promise.resolve({ ok: false, error: 'unknown PK action' });
}

function dispatchKnowledge(input, options) {
  input = input && typeof input === 'object' ? input : {};
  const settings = options.getSettings();
  const requestId = String(input.requestId || '').slice(0, 100);
  const kind = String(input.kind || (input.record && input.record.kind) || '');
  if (kind === 'pk') return dispatchPKDecision(input, options);
  if (String(input.action || '') === 'learn') {
    agentLog(options, 'knowledge.learn.start', {
      requestId: requestId, kind: kind,
      questionId: Number(input.questionId || input.record && input.record.questionId) || 0,
      hideId: Number(input.hideId || input.record && input.record.hideId) || 0
    });
    try {
      const store = getKnowledgeStore(settings, options);
      const record = input.record && typeof input.record === 'object' ? input.record : input;
      const saved = store.learn(record);
      agentLog(options, 'knowledge.learn.saved', {
        requestId: requestId, kind: saved.kind, recordCount: saved.count
      });
      // requestId 必须原样回传：Flash 用它把结果匹配到具体某道题。
      // 之前这里只有 {ok,count,kind}，Flash 匹配不到就会一直重发（见 DailyTasks.as dtLearnBonfireAnswer）。
      return Promise.resolve(Object.assign({ ok: true, requestId: requestId }, saved));
    } catch (error) {
      const reason = String(error && error.message || error).slice(0, 120);
      agentLog(options, 'knowledge.learn.error', {
        requestId: requestId, kind: kind, error: reason
      });
      // 被 safeRecord 判定为非法记录时补一条可读原因，避免只看到"写库失败"。
      return Promise.resolve({
        ok: false,
        requestId: requestId,
        error: reason === '无效的本地知识记录'
          ? '记录无效（kind/题目/选项/answerIndex 不合法）'
          : ('写库失败：' + reason)
      });
    }
  }
  return resolveKnowledge(input, settings, options.getModel, options).then(function (result) {
    return Object.assign({ requestId: requestId }, result.body);
  }).catch(function () {
    agentLog(options, 'knowledge.resolve.exception', { requestId: requestId, kind: kind });
    return { ok: false, requestId: requestId, error: '知识检索服务失败' };
  });
}

function handle(req, res, pathname, options) {
  if (pathname.indexOf(PREFIX + '/') !== 0) return false;
  if (pathname === ROUTE) {
    if (req.method !== 'GET') {
      reply(res, 405, { error: 'GET only' });
      return true;
    }
    reply(res, 200, sessionPayload(options.port, options.getSettings()));
    return true;
  }
  if (pathname !== CHAT_ROUTE && pathname !== KNOWLEDGE_RESOLVE_ROUTE
    && pathname !== KNOWLEDGE_LEARN_ROUTE && pathname !== PK_DECISION_ROUTE) {
    reply(res, 404, { error: 'unknown launcher route' });
    return true;
  }
  if (req.method !== 'POST') {
    reply(res, 405, { error: 'POST only' });
    return true;
  }
  if (!gameOriginAllowed(req)) {
    agentLog(options, 'http.reject-origin', { path: pathname, method: req.method });
    reply(res, 403, { error: 'game origin required' });
    return true;
  }
  agentLog(options, 'http.received', { path: pathname, method: req.method });
  readBody(req, res, function (input) {
    if (pathname === PK_DECISION_ROUTE) {
      input.kind = 'pk';
      dispatchKnowledge(input, options).then(function (result) {
        reply(res, result.ok ? 200 : 503, result);
      });
      return;
    }
    if (pathname === KNOWLEDGE_LEARN_ROUTE) {
      input.action = 'learn';
      dispatchKnowledge(input, options).then(function (result) {
        reply(res, result.ok ? 200 : 400, result);
      });
      return;
    }
    if (pathname === KNOWLEDGE_RESOLVE_ROUTE) {
      dispatchKnowledge(input, options).then(function (result) {
        reply(res, result.ok ? 200 : 503, result);
      });
      return;
    }

    const agent = String(input && input.agent || '');
    if (!Object.prototype.hasOwnProperty.call(AGENTS, agent)) {
      reply(res, 400, { error: 'unknown agent' });
      return;
    }
    const model = options.getModel();
    if (!model || !model.model || !model.baseUrl) {
      reply(res, 503, { error: '请先在设置中选择一个 AI 模型' });
      return;
    }
    if (activeModelCalls >= MAX_ACTIVE_MODEL_CALLS) {
      reply(res, 429, { error: 'AI 请求繁忙，请稍后重试' });
      return;
    }
    const source = Array.isArray(input.messages) ? input.messages
      : (input.prompt ? [{ role: 'user', content: input.prompt }] : []);
    if (!source.length || source.length > 20) {
      reply(res, 400, { error: 'messages 数量必须为 1-20 条' });
      return;
    }
    const messages = [{ role: 'system', content: AGENTS[agent] }];
    let chars = 0;
    for (let i = 0; i < source.length; i++) {
      const item = source[i] || {};
      const role = item.role === 'assistant' ? 'assistant' : 'user';
      const content = String(item.content || '').slice(0, 4000);
      chars += content.length;
      if (!content || chars > 16000) {
        reply(res, 400, { error: '消息内容为空或超出限制' });
        return;
      }
      messages.push({ role: role, content: content });
    }
    activeModelCalls++;
    callModel(model, messages).then(function (result) {
      if (result.status === 200) {
        reply(res, 200, { ok: true, agent: agent, model: model.name, answer: result.body.answer });
      } else {
        reply(res, result.status, result.body);
      }
    }).catch(function () {
      reply(res, 502, { error: 'AI 服务暂不可用' });
    }).then(function () {
      activeModelCalls = Math.max(0, activeModelCalls - 1);
    });
  });
  return true;
}

module.exports = {
  GAME_DATA_FILE: GAME_DATA_FILE,
  PREFIX: PREFIX,
  ROUTE: ROUTE,
  CHAT_ROUTE: CHAT_ROUTE,
  KNOWLEDGE_RESOLVE_ROUTE: KNOWLEDGE_RESOLVE_ROUTE,
  KNOWLEDGE_LEARN_ROUTE: KNOWLEDGE_LEARN_ROUTE,
  PK_DECISION_ROUTE: PK_DECISION_ROUTE,
  sessionPayload: sessionPayload,
  dispatchKnowledge: dispatchKnowledge,
  handle: handle
};
