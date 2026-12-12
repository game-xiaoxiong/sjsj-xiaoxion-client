'use strict';

(function () {
  const api = window.api;

  let accounts = [];
  let selectedIndex = null;
  let loggingIn = false;
  let pendingDelete = -1;
  let editIndex = null; // non-null while the add/edit modal is in edit mode
  let captchaCtx = null; // { username, password, captchaId } while dialog is open

  const $ = function (id) { return document.getElementById(id); };
  const listEl = $('accountList');
  const userField = $('userField');
  const passField = $('passField');
  const loginBtn = $('loginBtn');
  const messageEl = $('message');
  const countEl = $('windowCount');

  function setMessage(text, cls) {
    messageEl.textContent = text;
    messageEl.className = 'message' + (cls ? ' ' + cls : '');
  }

  function updateCount(n) {
    if (n > 0) {
      countEl.textContent = '已打开 ' + n + ' 个游戏窗口 · 点击左侧其他账号继续多开';
    } else {
      countEl.textContent = '';
    }
  }

  function rowBtn(text, title, disabled, onClick, cls) {
    const b = document.createElement('button');
    b.className = 'row-btn' + (cls ? ' ' + cls : '');
    b.textContent = text;
    b.title = title;
    b.disabled = !!disabled;
    b.addEventListener('click', function (e) {
      e.stopPropagation();
      if (!b.disabled) onClick();
    });
    return b;
  }

  function renderList() {
    const scrollTop = listEl.scrollTop; // 点击▲▼时焦点滚动会跳，重建后保持原位
    listEl.innerHTML = '';
    if (!accounts.length) {
      const empty = document.createElement('div');
      empty.className = 'empty';
      empty.textContent = '暂无账号\n点击下方「添加账号」';
      empty.style.whiteSpace = 'pre-line';
      listEl.appendChild(empty);
      return;
    }
    accounts.forEach(function (acc, idx) {
      const row = document.createElement('div');
      row.className = 'account-row' + (selectedIndex === idx ? ' selected' : '');

      const name = document.createElement('div');
      name.className = 'name';
      name.textContent = acc.Note ? acc.Note : acc.Username;
      row.appendChild(name);

      const sub = document.createElement('div');
      sub.className = 'sub';
      sub.textContent = acc.Username;
      row.appendChild(sub);

      const actions = document.createElement('div');
      actions.className = 'row-actions';
      actions.appendChild(rowBtn('▲', '上移', idx === 0, function () { moveAccount(idx, -1); }));
      actions.appendChild(rowBtn('▼', '下移', idx === accounts.length - 1, function () { moveAccount(idx, 1); }));
      actions.appendChild(rowBtn('✎', '编辑此账号', false, function () { openEditModal(idx); }, 'gold'));
      actions.appendChild(rowBtn('✕', '删除此账号', false, function () { askDelete(idx); }, 'danger'));
      row.appendChild(actions);

      row.addEventListener('click', function () {
        selectedIndex = idx;
        userField.value = acc.Username;
        passField.value = acc.Password;
        renderList();
        doLogin(acc.Username, acc.Password);
      });

      listEl.appendChild(row);
    });
    listEl.scrollTop = scrollTop;
  }

  async function refreshAccounts() {
    accounts = await api.getAccounts();
    renderList();
  }

  // ▲▼ 排序：写回 accounts.json 后顺序永久生效；选中项跟着账号走
  async function moveAccount(idx, delta) {
    const selected = selectedIndex;
    accounts = await api.moveAccount(idx, delta);
    if (selected === idx) selectedIndex = idx + delta;
    else if (selected === idx + delta) selectedIndex = idx;
    renderList();
  }

  // --- login -----------------------------------------------------------------

  function onLoginSuccess(username, result) {
    setMessage('登录成功：' + username + '，正在进入游戏...', 'ok');
    updateCount(result.count);
    passField.value = '';
    if (!result.flash) {
      setMessage('登录成功，但未检测到 Flash 插件（pepflashplayer.dll），游戏将无法显示', 'warn');
    }
  }

  async function doLogin(username, password, captcha) {
    if (loggingIn) return;
    username = String(username || '').trim();
    password = String(password || '');
    if (!username) { setMessage('请输入账号', 'err'); return; }
    if (!password) { setMessage('请输入密码', 'err'); return; }

    if (selectedIndex === null) {
      const idx = accounts.findIndex(function (a) { return a.Username === username; });
      if (idx >= 0) { selectedIndex = idx; renderList(); }
    }

    loggingIn = true;
    loginBtn.disabled = true;
    loginBtn.style.opacity = '0.6';
    setMessage('正在登录 ' + username + ' ...');

    try {
      const result = await api.login(username, password, captcha || null);
      if (result.ok) {
        onLoginSuccess(username, result);
      } else if (result.needCaptcha) {
        setMessage('4399 要求验证码验证：' + username, 'warn');
        openCaptchaModal(username, password, result);
      } else {
        setMessage('登录失败 (' + username + '): ' + (result.error || '未知错误'), 'err');
      }
    } catch (e) {
      setMessage('登录异常: ' + (e && e.message ? e.message : String(e)), 'err');
    } finally {
      loggingIn = false;
      loginBtn.disabled = false;
      loginBtn.style.opacity = '1';
    }
  }

  // --- captcha dialog ---------------------------------------------------------

  function setCaptchaBusy(busy) {
    $('captchaOk').disabled = busy;
    $('captchaRefreshBtn').disabled = busy;
  }

  function closeCaptchaModal() {
    $('captchaModal').classList.add('hidden');
    captchaCtx = null;
  }

  function openCaptchaModal(username, password, result) {
    captchaCtx = { username: username, password: password, captchaId: result.captchaId };
    const img = $('captchaImg');
    if (result.image) {
      img.src = result.image;
      img.style.display = '';
      $('captchaErr').textContent = result.error || '请输入验证码';
    } else {
      // image fetch failed upstream — retry once the dialog is up
      img.removeAttribute('src');
      img.style.display = 'none';
      $('captchaErr').textContent = '验证码加载中...';
    }
    $('captchaInput').value = '';
    $('captchaModal').classList.remove('hidden');
    setTimeout(function () { $('captchaInput').focus(); }, 30);
    if (!result.image) refreshCaptchaImg();
  }

  async function submitCaptcha() {
    if (!captchaCtx || loggingIn) return;
    const code = $('captchaInput').value.trim();
    if (!code) {
      $('captchaErr').textContent = '请输入验证码';
      $('captchaInput').focus();
      return;
    }
    const ctx = captchaCtx;
    loggingIn = true;
    setCaptchaBusy(true);
    $('captchaErr').textContent = '验证中...';
    try {
      const result = await api.login(ctx.username, ctx.password, {
        sessionId: ctx.captchaId,
        code: code
      });
      if (result.ok) {
        closeCaptchaModal();
        onLoginSuccess(ctx.username, result);
      } else if (result.needCaptcha) {
        // wrong code (or fresh challenge) — show the new image and keep asking
        captchaCtx.captchaId = result.captchaId;
        const img = $('captchaImg');
        if (result.image) {
          img.src = result.image;
          img.style.display = '';
          $('captchaErr').textContent = result.error || '验证码错误，请重新输入';
        } else {
          $('captchaErr').textContent = '验证码加载中...';
          refreshCaptchaImg();
        }
        $('captchaInput').value = '';
        $('captchaInput').focus();
        $('captchaInput').select();
      } else {
        closeCaptchaModal();
        setMessage('登录失败 (' + ctx.username + '): ' + (result.error || '未知错误'), 'err');
      }
    } catch (e) {
      $('captchaErr').textContent = '验证异常: ' + (e && e.message ? e.message : String(e));
    } finally {
      loggingIn = false;
      setCaptchaBusy(false);
    }
  }

  async function refreshCaptchaImg() {
    if (!captchaCtx) return;
    const ctx = captchaCtx;
    $('captchaErr').textContent = '换一张...';
    try {
      const r = await api.refreshCaptcha(ctx.username);
      if (r && r.ok) {
        if (!captchaCtx || captchaCtx !== ctx) return; // dialog closed meanwhile
        $('captchaImg').src = r.image;
        $('captchaImg').style.display = '';
        $('captchaErr').textContent = '';
        $('captchaInput').focus();
        $('captchaInput').select();
      } else {
        const err = (r && r.error) || '换一张失败';
        if (err.indexOf('过期') >= 0) {
          // challenge expired — restart the login to get a fresh one
          closeCaptchaModal();
          setMessage('验证码已过期，正在获取新验证码...', 'warn');
          doLogin(ctx.username, ctx.password);
          return;
        }
        $('captchaErr').textContent = err;
      }
    } catch (e) {
      $('captchaErr').textContent = '换一张失败: ' + (e && e.message ? e.message : String(e));
    }
  }

  // --- add / delete ---------------------------------------------------------

  function openAddModal() {
    editIndex = null;
    $('addModalTitle').textContent = '添加账号';
    $('addModalSub').textContent = '保存多个账号，方便多开登录';
    $('modalUser').value = '';
    $('modalPass').value = '';
    $('modalNote').value = '';
    $('addModal').classList.remove('hidden');
    setTimeout(function () { $('modalUser').focus(); }, 30);
  }

  function openEditModal(idx) {
    const acc = accounts[idx];
    if (!acc) return;
    editIndex = idx;
    $('addModalTitle').textContent = '编辑账号';
    $('addModalSub').textContent = '保存后仍保持原顺序，不会新增条目';
    $('modalUser').value = acc.Username;
    $('modalPass').value = acc.Password;
    $('modalNote').value = acc.Note || '';
    $('addModal').classList.remove('hidden');
    setTimeout(function () { $('modalUser').focus(); }, 30);
  }

  function closeAddModal() {
    editIndex = null;
    $('addModal').classList.add('hidden');
  }

  async function saveModalAccount() {
    const u = $('modalUser').value.trim();
    const p = $('modalPass').value;
    const n = $('modalNote').value.trim();

    if (!u) { setMessage('账号不能为空', 'err'); return; }
    if (!p) { setMessage('密码不能为空', 'err'); return; }

    const accData = {
      username: u,
      password: p,
      note: n
    };

    if (editIndex !== null) {
      const idx = editIndex;
      accounts = await api.updateAccount(idx, accData);
      selectedIndex = idx;
      editIndex = null;
      $('addModal').classList.add('hidden');
      renderList();
      setMessage('已更新账号 ' + u, 'ok');
      return;
    }
    accounts = await api.addAccount(accData);
    $('addModal').classList.add('hidden');
    renderList();
    setMessage('已保存账号，共 ' + accounts.length + ' 个', 'ok');
  }

  function askDelete(idx) {
    pendingDelete = idx;
    const acc = accounts[idx];
    $('confirmText').textContent = '确定删除 ' + (acc.Note || acc.Username) + ' 吗？';
    $('confirmModal').classList.remove('hidden');
  }

  async function confirmDelete() {
    if (pendingDelete >= 0) {
      accounts = await api.deleteAccount(pendingDelete);
      if (selectedIndex === pendingDelete) selectedIndex = null;
      else if (selectedIndex !== null && selectedIndex > pendingDelete) selectedIndex -= 1;
      pendingDelete = -1;
      renderList();
    }
    $('confirmModal').classList.add('hidden');
  }

  $('trayBtn').addEventListener('click', function () { api.minimizeToTray(); });

  // --- wiring ----------------------------------------------------------------

  loginBtn.addEventListener('click', function () {
    doLogin(userField.value, passField.value);
  });

  passField.addEventListener('keydown', function (e) {
    if (e.key === 'Enter') doLogin(userField.value, passField.value);
  });

  userField.addEventListener('keydown', function (e) {
    if (e.key === 'Enter') doLogin(userField.value, passField.value);
  });

  userField.addEventListener('input', function () {
    selectedIndex = null;
    renderList();
  });

  $('addBtn').addEventListener('click', openAddModal);
  $('modalSave').addEventListener('click', saveModalAccount);
  $('modalCancel').addEventListener('click', closeAddModal);
  $('modalUser').addEventListener('keydown', function (e) { if (e.key === 'Enter') saveModalAccount(); });
  $('modalPass').addEventListener('keydown', function (e) { if (e.key === 'Enter') saveModalAccount(); });
  $('modalNote').addEventListener('keydown', function (e) { if (e.key === 'Enter') saveModalAccount(); });

  $('confirmYes').addEventListener('click', confirmDelete);
  $('confirmNo').addEventListener('click', function () {
    pendingDelete = -1;
    $('confirmModal').classList.add('hidden');
  });

  $('captchaOk').addEventListener('click', submitCaptcha);
  $('captchaRefreshBtn').addEventListener('click', refreshCaptchaImg);
  $('captchaImg').addEventListener('click', refreshCaptchaImg);
  $('captchaCancel').addEventListener('click', function () {
    const name = captchaCtx ? captchaCtx.username : '';
    closeCaptchaModal();
    setMessage('已取消验证码验证：' + name, 'err');
  });
  $('captchaInput').addEventListener('keydown', function (e) {
    if (e.key === 'Enter') submitCaptcha();
  });

  document.addEventListener('keydown', function (e) {
    if (e.key !== 'Escape') return;
    if (!$('captchaModal').classList.contains('hidden')) $('captchaCancel').click();
  });

  api.onWindowsChanged(updateCount);

  // 托盘里点账号直接登录的反馈（登录窗被最小化到托盘时也能回来看到结果）
  api.onTrayLoginEvent(function (ev) {
    if (!ev) return;
    if (ev.type === 'success') {
      setMessage('托盘登录成功：' + ev.username + '，正在进入游戏...', 'ok');
      passField.value = '';
    } else if (ev.type === 'failed') {
      setMessage('托盘登录失败 (' + ev.username + '): ' + (ev.error || '未知错误'), 'err');
    } else if (ev.type === 'captcha') {
      selectedIndex = accounts.findIndex(function (a) { return a.Username === ev.username; });
      userField.value = ev.username;
      passField.value = ev.password;
      renderList();
      openCaptchaModal(ev.username, ev.password, {
        captchaId: ev.captchaId,
        image: ev.image,
        error: ev.error
      });
    }
  });

  (async function init() {
    await refreshAccounts();
    const count = await api.windowCount();
    updateCount(count);
    const st = await api.flashStatus();
    if (!st.path) {
      setMessage('未检测到 Flash 插件：请将 pepflashplayer.dll + manifest.json 放入 resources/flash/ 后重启', 'warn');
    }
  })();
})();
