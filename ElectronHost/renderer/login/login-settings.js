'use strict';

(function () {
  const api = window.api;
  const $ = function (id) { return document.getElementById(id); };
  const mask = $('settingsModal');
  let settings = null;

  function status(text, error) {
    const el = $('settingsSaveState');
    el.textContent = text || '';
    el.classList.toggle('err', !!error);
  }

  function render() {
    // AI 模型配置（单一）
    $('modelId').value = settings.model.id || '';
    $('modelName').value = settings.model.name || '';
    $('modelProvider').value = settings.model.provider || 'custom';
    $('modelBaseUrl').value = settings.model.baseUrl || '';
    $('modelModelId').value = settings.model.model || '';
    $('modelApiKey').value = '';
    $('modelApiKeySource').value = settings.model.apiKeySource === 'env' ? 'env' : 'static';
    $('modelApiKeyEnv').value = settings.model.apiKeyEnv || '';
    $('modelApiKey').placeholder = settings.model.hasApiKey
      ? '已保存密钥（留空保留；输入新值可替换）'
      : '粘贴 API Key（可选）';
    renderKeySource();
  }

  function renderKeySource() {
    const fromEnv = $('modelApiKeySource').value === 'env';
    $('staticApiKeyFields').classList.toggle('hidden', fromEnv);
    $('envApiKeyFields').classList.toggle('hidden', !fromEnv);
  }

  async function open() {
    mask.classList.remove('hidden');
    status('读取中…');
    try {
      settings = await api.getSettings();
      render();
      status('');
    } catch (error) {
      status('读取失败：' + (error.message || error), true);
    }
  }

  async function save() {
    const modelId = $('modelModelId').value.trim();
    const baseUrl = $('modelBaseUrl').value.trim();
    const keySource = $('modelApiKeySource').value;
    const keyEnv = $('modelApiKeyEnv').value.trim();
    const apiKey = $('modelApiKey').value.trim();
    if (!!baseUrl !== !!modelId) {
      status('API 地址和模型 ID 请同时填写，或同时留空以关闭模型。', true);
      return;
    }
    if (keySource === 'env' && keyEnv && !/^[A-Za-z_][A-Za-z0-9_]*$/.test(keyEnv)) {
      status('环境变量名称格式无效。', true);
      return;
    }
    if (keySource === 'env' && baseUrl && !keyEnv) {
      status('请填写 API Key 对应的环境变量名称。', true);
      return;
    }
    const model = {
      id: $('modelId').value.trim() || ('model-' + Date.now()),
      name: $('modelName').value.trim() || modelId || '自定义模型',
      provider: $('modelProvider').value.trim() || 'custom',
      baseUrl: baseUrl,
      model: modelId,
      apiKeySource: keySource,
      apiKeyEnv: keyEnv
    };

    // 验证 baseUrl
    if (model.baseUrl) {
      try {
        const u = new URL(model.baseUrl);
        if ((u.protocol !== 'https:' && u.protocol !== 'http:')
          || u.username || u.password || u.search || u.hash) throw new Error();
      } catch (_) {
        status('API 地址须为有效的 HTTP(S) 地址，且不能包含账号密码。', true);
        return;
      }
      if (!model.model) {
        status('填写 API 地址时，模型 ID 不能为空。', true);
        return;
      }
    }

    const payload = {
      model: model
    };

    if (apiKey) {
      payload.model.apiKey = apiKey;
    }
    if (!baseUrl && !modelId) payload.model.clear = true;

    $('settingsSave').disabled = true;
    status('正在保存…');
    try {
      settings = await api.saveSettings(payload);
      render();
      status('设置已保存');
    } catch (error) {
      status('保存失败：' + (error.message || error), true);
    } finally {
      $('settingsSave').disabled = false;
    }
  }

  $('settingsBtn').addEventListener('click', open);
  $('settingsClose').addEventListener('click', function () { mask.classList.add('hidden'); });
  mask.addEventListener('mousedown', function (event) {
    if (event.target === mask) mask.classList.add('hidden');
  });
  $('modelApiKeySource').addEventListener('change', renderKeySource);
  $('settingsSave').addEventListener('click', save);
  document.addEventListener('keydown', function (event) {
    if (event.key === 'Escape' && !mask.classList.contains('hidden')) mask.classList.add('hidden');
  });
})();
