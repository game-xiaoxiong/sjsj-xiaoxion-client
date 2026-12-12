'use strict';

const fs = require('fs');
const path = require('path');
const childProcess = require('child_process');

const DEFAULTS = {
  theme: 'current',
  answerer: { aiAssist: true, vectorStorePath: '' },
  agents: { pk: true, quiz: true, dungeon: true },
  // 校场 PK：实时指挥频率（auto 按实测延迟自适应）、回放录制、策略来源。
  pk: {
    commander: { enabled: true, rateMode: 'auto', eventMinIntervalMs: 250 },
    replay: { enabled: true },
    policyMode: 'rule'
  },
  activeModelId: '',
  models: []
};

function normalizePk(value) {
  const src = value && typeof value === 'object' ? value : {};
  const commander = src.commander && typeof src.commander === 'object' ? src.commander : {};
  const replay = src.replay && typeof src.replay === 'object' ? src.replay : {};
  const rateMode = ['auto', 'hz2', 'hz1', 'event'].indexOf(String(commander.rateMode)) >= 0
    ? String(commander.rateMode) : 'auto';
  const interval = Number(commander.eventMinIntervalMs);
  return {
    commander: {
      enabled: commander.enabled === undefined ? true : !!commander.enabled,
      rateMode: rateMode,
      eventMinIntervalMs: Math.max(100, Math.min(2000, Number.isFinite(interval) ? interval : 250))
    },
    replay: { enabled: replay.enabled === undefined ? true : !!replay.enabled },
    policyMode: ['rule', 'bc', 'hybrid'].indexOf(String(src.policyMode)) >= 0
      ? String(src.policyMode) : 'rule'
  };
}

function clone(value) {
  return JSON.parse(JSON.stringify(value));
}

function cleanText(value, limit) {
  return String(value == null ? '' : value).trim().slice(0, limit);
}

function validBaseUrl(value) {
  try {
    const u = new URL(String(value || '').trim());
    return (u.protocol === 'https:' || u.protocol === 'http:')
      && !u.username && !u.password && !u.search && !u.hash && u.hostname.length > 0;
  } catch (_) {
    return false;
  }
}

function dpapi(value, unprotect) {
  const method = unprotect ? 'Unprotect' : 'Protect';
  const script = "$ErrorActionPreference='Stop'; Add-Type -AssemblyName System.Security; "
    + "$b=[Convert]::FromBase64String([Console]::In.ReadToEnd()); "
    + "[Console]::Out.Write([Convert]::ToBase64String("
    + "[System.Security.Cryptography.ProtectedData]::" + method
    + "($b,$null,[System.Security.Cryptography.DataProtectionScope]::CurrentUser)))";
  const result = childProcess.spawnSync('powershell.exe', [
    '-NoProfile', '-NonInteractive', '-Command', script
  ], {
    input: unprotect ? String(value) : Buffer.from(String(value), 'utf8').toString('base64'),
    encoding: 'utf8',
    windowsHide: true,
    timeout: 5000,
    maxBuffer: 1024 * 1024
  });
  if (result.error || result.status !== 0 || !String(result.stdout || '').trim()) {
    throw new Error('Windows DPAPI encryption failed');
  }
  const output = Buffer.from(String(result.stdout).trim(), 'base64');
  return unprotect ? output.toString('utf8') : output.toString('base64');
}

function createSettingsStore(userDataPath, safeStorage, options) {
  options = options || {};
  const defaultVectorStorePath = cleanText(options.defaultVectorStorePath, 1024);
  const file = path.join(userDataPath, 'settings.json');
  let cache = null;
  let decryptedKeys = Object.create(null);

  function decryptKey(model) {
    if (!model) return '';
    if (model.apiKeyEncrypted && String(model.apiKeyEncrypted).indexOf('safe:') === 0
      && safeStorage && safeStorage.isEncryptionAvailable()) {
      try {
        return safeStorage.decryptString(Buffer.from(model.apiKeyEncrypted.slice(5), 'base64'));
      } catch (_) { return ''; }
    }
    if (model.apiKeyEncrypted && String(model.apiKeyEncrypted).indexOf('dpapi:') === 0
      && process.platform === 'win32') {
      try { return dpapi(model.apiKeyEncrypted.slice(6), true); } catch (_) { return ''; }
    }
    // Legacy safeStorage value written before the prefix was introduced.
    if (model.apiKeyEncrypted && safeStorage && safeStorage.isEncryptionAvailable()) {
      try { return safeStorage.decryptString(Buffer.from(model.apiKeyEncrypted, 'base64')); } catch (_) { return ''; }
    }
    return '';
  }

  function getCachedKey(model) {
    if (!model) return '';
    const id = cleanText(model.id, 80);
    if (id && Object.prototype.hasOwnProperty.call(decryptedKeys, id)) return decryptedKeys[id];
    const key = decryptKey(model);
    if (id) decryptedKeys[id] = key;
    return key;
  }

  function encodeKey(key) {
    if (safeStorage && safeStorage.isEncryptionAvailable()) {
      return { apiKeyEncrypted: 'safe:' + safeStorage.encryptString(key).toString('base64') };
    }
    if (process.platform === 'win32') return { apiKeyEncrypted: 'dpapi:' + dpapi(key, false) };
    throw new Error('当前系统不支持安全保存 API Key，未保存该密钥');
  }

  function read() {
    if (cache) return cache;
    let raw = {};
    try { raw = JSON.parse(fs.readFileSync(file, 'utf8')); } catch (_) { /* first run */ }
    const value = Object.assign(clone(DEFAULTS), raw || {});
    value.answerer = Object.assign({}, DEFAULTS.answerer, value.answerer || {});
    value.agents = Object.assign({}, DEFAULTS.agents, value.agents || {});
    value.pk = normalizePk(value.pk);
    value.answerer.vectorStorePath = cleanText(value.answerer.vectorStorePath, 1024)
      || defaultVectorStorePath;
    value.models = Array.isArray(value.models) ? value.models.slice(0, 20) : [];
    value.theme = value.theme === 'fresh' ? 'fresh' : 'current';
    cache = value;
    return cache;
  }

  function write(value) {
    fs.mkdirSync(userDataPath, { recursive: true });
    const temp = file + '.tmp';
    fs.writeFileSync(temp, JSON.stringify(value, null, 2), { encoding: 'utf8', mode: 0o600 });
    fs.renameSync(temp, file);
    cache = value;
    decryptedKeys = Object.create(null);
  }

  function getPublic() {
    const value = read();
    return {
      theme: value.theme,
      answerer: {
        aiAssist: !!value.answerer.aiAssist,
        vectorStorePath: cleanText(value.answerer.vectorStorePath, 1024)
      },
      agents: {
        pk: true,
        quiz: true,
        dungeon: true
      },
      pk: normalizePk(value.pk),
      activeModelId: cleanText(value.activeModelId, 80),
      models: value.models.map(function (m) {
        return {
          id: cleanText(m.id, 80),
          name: cleanText(m.name, 80),
          provider: cleanText(m.provider, 30),
          baseUrl: cleanText(m.baseUrl, 300),
          model: cleanText(m.model, 120),
          // Do not launch DPAPI/PowerShell just to paint the UI or service a
          // five-second game status poll. Presence of the encrypted blob is enough.
          hasApiKey: !!m.apiKeyEncrypted
        };
      })
    };
  }

  function save(input) {
    input = input && typeof input === 'object' ? input : {};
    const old = read();
    const next = clone(DEFAULTS);
    next.theme = input.theme === 'fresh' ? 'fresh' : 'current';
    next.answerer.aiAssist = input.answerer && input.answerer.aiAssist !== undefined
      ? !!input.answerer.aiAssist : true;
    next.answerer.vectorStorePath = cleanText(input.answerer && input.answerer.vectorStorePath, 1024)
      || defaultVectorStorePath;
    next.agents = { pk: true, quiz: true, dungeon: true };
    // 未提供 pk 字段时保留原值（设置页暂未暴露 PK 选项，不能用默认值覆盖手工配置）。
    next.pk = input.pk === undefined ? normalizePk(old.pk) : normalizePk(input.pk);

    const oldById = Object.create(null);
    old.models.forEach(function (m) { if (m && m.id) oldById[m.id] = m; });
    const seen = Object.create(null);
    const models = [];
    (Array.isArray(input.models) ? input.models : []).slice(0, 20).forEach(function (m, index) {
      if (!m || typeof m !== 'object') return;
      const id = cleanText(m.id, 80) || ('model-' + Date.now() + '-' + index);
      if (seen[id]) return;
      const baseUrl = cleanText(m.baseUrl, 300);
      if (!validBaseUrl(baseUrl)) return;
      seen[id] = true;
      const oldModel = oldById[id];
      const key = cleanText(m.apiKey, 2048);
      const record = {
        id: id,
        name: cleanText(m.name, 80) || '自定义模型',
        provider: cleanText(m.provider, 30) || 'custom',
        baseUrl: baseUrl.replace(/\/+$/, ''),
        model: cleanText(m.model, 120)
      };
      if (key) Object.assign(record, encodeKey(key));
      else if (oldModel && oldModel.apiKeyEncrypted) record.apiKeyEncrypted = oldModel.apiKeyEncrypted;
      models.push(record);
    });
    next.models = models;
    const active = cleanText(input.activeModelId, 80);
    next.activeModelId = models.some(function (m) { return m.id === active; }) ? active : '';
    write(next);
    return getPublic();
  }

  function getRuntimeModel() {
    const value = read();
    const model = value.models.find(function (m) { return m.id === value.activeModelId; });
    if (model) {
      return {
        id: model.id,
        name: model.name,
        provider: model.provider,
        baseUrl: model.baseUrl,
        model: model.model,
        apiKey: getCachedKey(model)
      };
    }

    // Optional env fallback: allows pre-configuring SenseNova key via system env var
    // without persisting the secret into settings.json.
    const envKey = cleanText(process.env.sensenova || process.env.SENSENOVA || '', 2048);
    if (envKey) {
      return {
        id: 'env-sensenova',
        name: 'SenseNova (env)',
        provider: 'sensenova',
        baseUrl: cleanText(process.env.SENSENOVA_BASE_URL || process.env.sensenova_base_url, 300) || 'https://token.sensenova.cn/v1',
        model: cleanText(process.env.SENSENOVA_MODEL || process.env.sensenova_model, 120) || 'sensenova-6.8-flash',
        apiKey: envKey
      };
    }
    return null;
  }

  return { getPublic: getPublic, save: save, getRuntimeModel: getRuntimeModel };
}

module.exports = { createSettingsStore: createSettingsStore };
