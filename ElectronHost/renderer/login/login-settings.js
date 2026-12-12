'use strict';

(function () {
  const api = window.api;
  const $ = function (id) { return document.getElementById(id); };
  const mask = $('settingsModal');
  let settings = null;
  let editingId = null;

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

  function renderModels() {
    const list = $('modelList');
    list.innerHTML = '';
    if (!settings.models.length) {
      const empty = document.createElement('div');
      empty.className = 'model-empty';
      empty.textContent = '还没有模型配置';
      list.appendChild(empty);
    }
    settings.models.forEach(function (model) {
      const row = document.createElement('div');
      row.className = 'model-row' + (model.id === settings.activeModelId ? ' active' : '');
      const radio = document.createElement('input');
      radio.type = 'radio';
      radio.name = 'activeModel';
      radio.checked = model.id === settings.activeModelId;
      radio.title = '设为启用模型';
      radio.addEventListener('change', function () {
        settings.activeModelId = model.id;
        renderModels();
      });
      const pick = document.createElement('button');
      pick.type = 'button';
      pick.className = 'model-pick';
      const name = document.createElement('b');
      name.textContent = model.name || model.model || '未命名模型';
      const meta = document.createElement('small');
      meta.textContent = (model.provider || 'custom') + ' · ' + (model.model || '未设置模型 ID')
        + (model.hasApiKey ? '' : ' · 未配置 API Key');
      pick.appendChild(name);
      pick.appendChild(meta);
      pick.addEventListener('click', function () { editModel(model.id); });
      row.appendChild(radio);
      row.appendChild(pick);
      list.appendChild(row);
    });
  }

  function fillEditor(model) {
    editingId = model ? model.id : null;
    $('modelName').value = model ? model.name || '' : '';
    $('modelBaseUrl').value = model ? model.baseUrl || '' : '';
    $('modelId').value = model ? model.model || '' : '';
    $('modelApiKey').value = '';
    $('modelApiKey').placeholder = model && model.hasApiKey
      ? '已保存密钥（留空保留；输入新值可替换）'
      : '粘贴 API Key（可选）';
    $('modelDelete').disabled = !model;
    $('modelHint').textContent = model
      ? '编辑中：' + (model.name || model.id) + '。API Key 不会回显。'
      : '可添加多个模型并选择一个启用。API Key 使用系统加密保存在本机。';
  }

  function editModel(id) {
    fillEditor(settings.models.find(function (m) { return m.id === id; }) || null);
  }

  function render() {
    applyTheme(settings.theme);
    $('answerAi').checked = !!settings.answerer.aiAssist;
    $('vectorPath').value = settings.answerer.vectorStorePath || '';
    renderModels();
    fillEditor(null);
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

  function addPreset(provider) {
    const presets = {
      // 2026-11-30 实测（test/live-check.js）：flash 26/26 成功且全对、P50≈1.5s、最大 2.3s，
      // flash-lite 偶发整请求挂起（约 6%，每次十几秒才超时），答题链路会因此退回随机兜底。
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
    const model = {
      id: 'model-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 7),
      name: preset.name,
      provider: preset.provider,
      baseUrl: preset.baseUrl,
      model: preset.model,
      hasApiKey: false
    };
    settings.models.push(model);
    if (!settings.activeModelId) settings.activeModelId = model.id;
    editingId = model.id;
    $('modelName').value = model.name;
    $('modelBaseUrl').value = model.baseUrl;
    $('modelId').value = model.model;
    $('modelApiKey').value = '';
    $('modelApiKey').placeholder = '粘贴 API Key（可选）';
    $('modelDelete').disabled = false;
    $('modelHint').textContent = '已创建模型草稿，请补充配置后保存模型。';
    renderModels();
  }

  function saveModel() {
    const name = $('modelName').value.trim();
    const baseUrl = $('modelBaseUrl').value.trim();
    const modelName = $('modelId').value.trim();
    if (!name || !baseUrl || !modelName) {
      $('modelHint').textContent = '请填写模型名称、API 地址和模型 ID。';
      return;
    }
    try {
      const u = new URL(baseUrl);
      if ((u.protocol !== 'https:' && u.protocol !== 'http:')
        || u.username || u.password || u.search || u.hash) throw new Error();
    } catch (_) {
      $('modelHint').textContent = 'API 地址须为有效的 HTTP(S) 地址，且不能包含账号密码。';
      return;
    }
    const existing = settings.models.find(function (m) { return m.id === editingId; });
    const model = existing ? Object.assign({}, existing) : {
      id: 'model-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 7),
      provider: 'custom',
      hasApiKey: false
    };
    model.name = name;
    model.baseUrl = baseUrl.replace(/\/+$/, '');
    model.model = modelName;
    model.apiKey = $('modelApiKey').value.trim();
    if (model.apiKey) model.hasApiKey = true;
    if (existing) {
      settings.models = settings.models.map(function (m) { return m.id === existing.id ? model : m; });
    } else {
      settings.models.push(model);
      if (!settings.activeModelId) settings.activeModelId = model.id;
    }
    editingId = model.id;
    renderModels();
    fillEditor(model);
    status('模型已更新，请保存设置');
  }

  function deleteModel() {
    if (!editingId) return;
    const removed = editingId;
    settings.models = settings.models.filter(function (model) { return model.id !== removed; });
    if (settings.activeModelId === removed) settings.activeModelId = settings.models[0] ? settings.models[0].id : '';
    fillEditor(null);
    renderModels();
    status('模型已移除，请保存设置确认');
  }

  async function save() {
    const theme = document.querySelector('input[name="theme"]:checked');
    settings.theme = theme ? theme.value : 'current';
    settings.answerer = {
      aiAssist: $('answerAi').checked,
      vectorStorePath: $('vectorPath').value.trim()
    };
    settings.agents = { pk: true, quiz: true, dungeon: true };
    $('settingsSave').disabled = true;
    status('正在保存…');
    try {
      settings = await api.saveSettings(settings);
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
  $('modelSave').addEventListener('click', saveModel);
  $('modelDelete').addEventListener('click', deleteModel);
  $('settingsSave').addEventListener('click', save);
  document.addEventListener('keydown', function (event) {
    if (event.key === 'Escape' && !mask.classList.contains('hidden')) mask.classList.add('hidden');
  });
})();
