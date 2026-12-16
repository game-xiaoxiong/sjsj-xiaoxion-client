'use strict';

const fs = require('fs');
const path = require('path');
const childProcess = require('child_process');

const DEFAULTS = {
  theme: 'current',
  // AI 模型：单一配置（API 地址、模型 ID、API Key）
  model: {
    id: '',
    name: '',
    provider: 'custom',
    baseUrl: '',
    model: '',
    apiKeySource: 'static',
    apiKeyEnv: '',
    apiKeyEncrypted: ''
  },
  // 向量知识库目录（所有 AI 功能共用：答题器、PK、副本等）
  // 文件命名约定：dati-knowledge.json (答题器)、pk-knowledge.json (PK)、dungeon-knowledge.json (副本)...
  vectorStorePath: '',
  // 校场 PK：实时指挥频率、回放录制、策略来源
  pk: {
    commander: { enabled: true, rateMode: 'auto', eventMinIntervalMs: 250 },
    replay: { enabled: true },
    policyMode: 'rule'
  }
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
    value.model = Object.assign({}, DEFAULTS.model, value.model || {});
    value.vectorStorePath = cleanText(value.vectorStorePath, 1024) || defaultVectorStorePath;
    value.pk = normalizePk(value.pk);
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
      model: {
        id: cleanText(value.model.id, 80),
        name: cleanText(value.model.name, 80),
        provider: cleanText(value.model.provider, 30),
        baseUrl: cleanText(value.model.baseUrl, 300),
        model: cleanText(value.model.model, 120),
        apiKeySource: value.model.apiKeySource === 'env' ? 'env' : 'static',
        apiKeyEnv: cleanText(value.model.apiKeyEnv, 128),
        hasApiKey: !!value.model.apiKeyEncrypted
      },
      vectorStorePath: cleanText(value.vectorStorePath, 1024),
      pk: normalizePk(value.pk)
    };
  }

  function save(input) {
    input = input && typeof input === 'object' ? input : {};
    const old = read();
    const next = clone(DEFAULTS);
    next.theme = input.theme === undefined ? old.theme : (input.theme === 'fresh' ? 'fresh' : 'current');

    // 模型配置（单一）
    const modelInput = input.model || {};
    const baseUrl = cleanText(modelInput.baseUrl, 300);
    if (modelInput.clear === true) {
      next.model = clone(DEFAULTS.model);
    } else if (validBaseUrl(baseUrl)) {
      const key = cleanText(modelInput.apiKey, 2048);
      const keySource = modelInput.apiKeySource === 'env' ? 'env' : 'static';
      const keyEnv = cleanText(modelInput.apiKeyEnv, 128);
      if (keySource === 'env' && keyEnv && !/^[A-Za-z_][A-Za-z0-9_]*$/.test(keyEnv)) {
        throw new Error('环境变量名称格式无效');
      }
      const record = {
        id: cleanText(modelInput.id, 80) || ('model-' + Date.now()),
        name: cleanText(modelInput.name, 80) || '自定义模型',
        provider: cleanText(modelInput.provider, 30) || 'custom',
        baseUrl: baseUrl.replace(/\/+$/, ''),
        model: cleanText(modelInput.model, 120),
        apiKeySource: keySource,
        apiKeyEnv: keySource === 'env' ? keyEnv : ''
      };
      if (key) Object.assign(record, encodeKey(key));
      else if (old.model && old.model.apiKeyEncrypted) record.apiKeyEncrypted = old.model.apiKeyEncrypted;
      next.model = record;
    } else {
      next.model = Object.assign({}, old.model);
    }

    next.vectorStorePath = input.vectorStorePath === undefined
      ? (cleanText(old.vectorStorePath, 1024) || defaultVectorStorePath)
      : (cleanText(input.vectorStorePath, 1024) || defaultVectorStorePath);
    next.pk = input.pk === undefined ? normalizePk(old.pk) : normalizePk(input.pk);
    write(next);
    return getPublic();
  }

  function getRuntimeModel() {
    const value = read();
    if (value.model && value.model.baseUrl) {
      const keySource = value.model.apiKeySource === 'env' ? 'env' : 'static';
      const apiKey = keySource === 'env'
        ? cleanText(process.env[cleanText(value.model.apiKeyEnv, 128)] || '', 2048)
        : getCachedKey(value.model);
      return {
        id: value.model.id,
        name: value.model.name,
        provider: value.model.provider,
        baseUrl: value.model.baseUrl,
        model: value.model.model,
        apiKey: apiKey
      };
    }
    return null;
  }

  return { getPublic: getPublic, save: save, getRuntimeModel: getRuntimeModel };
}

module.exports = { createSettingsStore: createSettingsStore };
