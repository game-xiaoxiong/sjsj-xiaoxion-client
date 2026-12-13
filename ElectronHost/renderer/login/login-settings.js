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

  function applyTheme(theme) {
    const value = theme === 'fresh' ? 'fresh' : 'current';
    document.documentElement.setAttribute('data-theme', value);
    const radio = document.querySelector('input[name="theme"][value="' + value + '"]');
    if (radio) radio.checked = true;
  }

  api.getSettings().then(function (value) {
    if (value) {
      settings = value;
      applyTheme(settings.theme);
    }
  }).catch(function () { /* settings panel reports load errors when opened */ });

  function render() {
    applyTheme(settings.theme);
    // AI 模型配置（单一）
    $('modelId').value = settings.model.id || '';
    $('modelName').value = settings.model.name || '';
    $('modelProvider').value = settings.model.provider || 'custom';
    $('modelBaseUrl').value = settings.model.baseUrl || '';
    $('modelModelId').value = settings.model.model || '';
    $('modelApiKey').value = '';
    $('modelApiKey').placeholder = settings.model.hasApiKey
      ? '已保存密钥（留空保留；输入新值可替换）'
      : '粘贴 API Key（可选）';

    // 向量知识库目录
    $('vectorPath').value = settings.vectorStorePath || '';

    // PK 设置
    const pk = settings.pk || {};
    const cmd = pk.commander || {};
    $('pkEnabled').checked = cmd.enabled !== false;
    $('pkRateMode').value = cmd.rateMode || 'auto';
    $('pkInterval').value = cmd.eventMinIntervalMs || 250;
    $('pkReplay').checked = (pk.replay || {}).enabled !== false;
    $('pkPolicyMode').value = pk.policyMode || 'rule';
  }

  async function open() {
    mask.classList.remove('hidden');
    status('读取中…');
    try {
      settings = await api.getSettings();
      render();
      const runtime = await api.settingsRuntime();
      $('sessionPort').textContent = runtime.port
        ? '游戏会话端口：' + runtime.host + ':' + runtime.port + '（动态 / 仅本机） · 已开窗口 ' + runtime.gameWindows
        : '游戏会话端口：当前未启动（登录游戏时自动分配）';
      status('');
    } catch (error) {
      status('读取失败：' + (error.message || error), true);
    }
  }

  async function save() {
    const theme = document.querySelector('input[name="theme"]:checked');
    const modelId = $('modelModelId').value.trim();
    const model = {
      id: $('modelId').value.trim() || ('model-' + Date.now()),
      name: $('modelName').value.trim() || modelId || '自定义模型',
      provider: $('modelProvider').value.trim() || 'custom',
      baseUrl: $('modelBaseUrl').value.trim(),
      model: modelId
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

    const apiKey = $('modelApiKey').value.trim();
    const payload = {
      theme: theme ? theme.value : 'current',
      model: model,
      vectorStorePath: $('vectorPath').value.trim(),
      pk: {
        commander: {
          enabled: $('pkEnabled').checked,
          rateMode: $('pkRateMode').value,
          eventMinIntervalMs: Number($('pkInterval').value) || 250
        },
        replay: { enabled: $('pkReplay').checked },
        policyMode: $('pkPolicyMode').value
      }
    };

    if (apiKey) {
      payload.model.apiKey = apiKey;
    }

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

  function addPreset(provider) {
    const presets = {
      sensenova: {
        name: '日日新 SenseNova 6.8 Flash',
        provider: 'sensenova',
        baseUrl: 'https://token.sensenova.cn/v1',
        model: 'sensenova-6.8-flash'
      },
      openai: { name: 'OpenAI', provider: 'openai', baseUrl: 'https://api.openai.com/v1', model: 'gpt-4o-mini' },
      deepseek: { name: 'DeepSeek', provider: 'deepseek', baseUrl: 'https://api.deepseek.com/v1', model: 'deepseek-chat' },
      custom: { name: '自定义模型', provider: 'custom', baseUrl: '', model: '' }
    };
    const preset = presets[provider] || presets.custom;
    $('modelName').value = preset.name;
    $('modelProvider').value = preset.provider;
    $('modelBaseUrl').value = preset.baseUrl;
    $('modelModelId').value = preset.model;
    $('modelApiKey').value = '';
    $('modelApiKey').placeholder = '粘贴 API Key（可选）';
    $('modelId').value = '';
    status('已加载预设配置，请补充 API Key 后保存');
  }

  $('settingsBtn').addEventListener('click', open);
  $('settingsClose').addEventListener('click', function () { mask.classList.add('hidden'); });
  mask.addEventListener('mousedown', function (event) {
    if (event.target === mask) mask.classList.add('hidden');
  });
  document.querySelectorAll('.settings-tab').forEach(function (tab) {
    tab.addEventListener('click', function () {
      document.querySelectorAll('.settings-tab').forEach(function (item) {
        item.classList.toggle('on', item === tab);
      });
      document.querySelectorAll('.settings-pane').forEach(function (pane) {
        pane.classList.toggle('on', pane.getAttribute('data-settings-pane') === tab.getAttribute('data-settings-tab'));
      });
    });
  });
  document.querySelectorAll('input[name="theme"]').forEach(function (radio) {
    radio.addEventListener('change', function () { applyTheme(radio.value); });
  });
  $('vectorBrowse').addEventListener('click', async function () {
    const path = await api.pickVectorDir();
    if (path) $('vectorPath').value = path;
  });
  $('vectorClear').addEventListener('click', function () { $('vectorPath').value = ''; });
  document.querySelectorAll('[data-model-preset]').forEach(function (button) {
    button.addEventListener('click', function () { addPreset(button.getAttribute('data-model-preset')); });
  });
  $('settingsSave').addEventListener('click', save);
  document.addEventListener('keydown', function (event) {
    if (event.key === 'Escape' && !mask.classList.contains('hidden')) mask.classList.add('hidden');
  });
})();