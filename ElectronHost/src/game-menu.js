'use strict';

// 窗口底部功能菜单 → 直接调用 SWF 功能（不再模拟按键、不依赖键盘焦点）。
//
// 按钮点击把 {cmd} 发到主进程，这里转发给同一窗口的所有 frame；
// game-preload.js 在 game.html 的 frame 里拿到 SWF 元素，调用 ExternalInterface
// 暴露的 mytCommand(cmd)。Flash 侧 Hook.as 的 runCommand() 与键盘走同一套逻辑
// （脚本互斥、"请进入游戏后再启动脚本" 校验、HUD 刷新全部复用）。

const ALLOWED = [
  'campaign',   // 城池征战
  'tm',         // 天命兽剧情副本
  'tm_config',  // 天命兽（带配置启动/关闭）
  'star_config', // 星魂石（带配置启动/关闭）
  'catch_config', // 魂器捕捉（带配置启动/关闭，可指定武魂）
  'lotus',      // 轮回莲台
  'daily',      // 日常副本
  'daily_config', // 一键日常（副本多选 + 功能勾选）
  'bonfire_test', // 单独测试煮酒答题（完整15题）
  'catchcat_test', // 单独测试躲猫猫
  'soul_upgrade', // 一键升级出战武魂（其他 → 其他功能）
  'star',       // 星魂石
  'capture',    // 魂器捕捉
  'pk',         // 校场 PK
  'pk_config',  // 校场PK局数/AI/追踪配置
  'pk_test',    // 测试PK（公平约战模式）
  'pk_test_config', // 测试PK配置
  'sx_config',  // 双相归一玩法（其他 → 现时活动）
  'jchain',     // J 连 / 普工连击
  'fps',        // 帧率
  'attackrate', // 攻击频率
  'collect',    // 采集上报
  'ai',         // AI 托管
  'help'        // 帮助面板
];

function register(ipcMain, findByWcId, logDailyAgent) {
  const lastControllerState = new Map();
  ipcMain.on('game-menu-command', function (e, data) {
    const gw = findByWcId(e.sender.id);
    if (!gw || !gw.win || gw.win.isDestroyed()) return;
    // 简单命令是字符串；带参数的（天命兽配置）是 {cmd, opts}
    let cmd, payload;
    if (data && typeof data === 'object') {
      cmd = String(data.cmd || '');
      payload = { cmd: cmd, opts: String(data.opts || '').slice(0, 500) };
    } else {
      cmd = String(data || '');
      payload = cmd;
    }
    if (ALLOWED.indexOf(cmd) < 0) return;
    gw.log('menu command: ' + cmd + (payload.opts ? ' opts=' + payload.opts : ''));
    // 广播到本窗口所有 frame；game.html 那个 frame 的 preload 负责调 SWF。
    try {
      gw.win.webContents.send('game-menu-command', payload);
    } catch (err) {
      gw.log('menu command send failed: ' + (err && err.message ? err.message : err));
    }
  });

  // SWF 提示（"请先进入游戏"等）→ wrapper 显示
  ipcMain.on('game-menu-notify', function (e, msg) {
    const gw = findByWcId(e.sender.id);
    if (!gw || !gw.win || gw.win.isDestroyed()) return;
    try {
      gw.win.webContents.send('game-menu-notify', String(msg).slice(0, 200));
    } catch (err) { /* ignore */ }
  });

  // wrapper 菜单建好后主动要副本列表（避免 hookReady 太早、wrapper 还没监听）
  ipcMain.on('game-menu-tmdungeons-request', function (e) {
    const gw = findByWcId(e.sender.id);
    if (!gw || !gw.win || gw.win.isDestroyed()) return;
    try { gw.win.webContents.send('game-menu-tmdungeons-request'); } catch (err) { /* ignore */ }
  });

  // SWF 的副本列表 → wrapper 填充"指定副本"下拉框
  ipcMain.on('game-menu-tmdungeons', function (e, text) {
    const gw = findByWcId(e.sender.id);
    if (!gw || !gw.win || gw.win.isDestroyed()) return;
    try {
      gw.win.webContents.send('game-menu-tmdungeons', String(text).slice(0, 4000));
    } catch (err) { /* ignore */ }
  });

  // wrapper 菜单建好后主动要魂器捕捉武魂列表（捕捉面板数据可能还没同步）
  ipcMain.on('game-menu-catchsouls-request', function (e) {
    const gw = findByWcId(e.sender.id);
    if (!gw || !gw.win || gw.win.isDestroyed()) return;
    try { gw.win.webContents.send('game-menu-catchsouls-request'); } catch (err) { /* ignore */ }
  });

  // SWF 的魂器捕捉武魂列表 → wrapper 填充"指定武魂"下拉框
  ipcMain.on('game-menu-catchsouls', function (e, text) {
    const gw = findByWcId(e.sender.id);
    if (!gw || !gw.win || gw.win.isDestroyed()) return;
    try {
      gw.win.webContents.send('game-menu-catchsouls', String(text).slice(0, 4000));
    } catch (err) { /* ignore */ }
  });

  // game.html frame 定时上报 SWF 状态 → 广播给本窗口所有 frame，wrapper 更新按钮。
  ipcMain.on('game-menu-state', function (e, json) {
    const gw = findByWcId(e.sender.id);
    if (!gw || !gw.win || gw.win.isDestroyed()) return;
    try {
      gw.win.webContents.send('game-menu-state', String(json).slice(0, 4000));
    } catch (err) { /* ignore */ }
  });

  // 游戏 frame 通过本地会话端口探测主控板 → wrapper 基础页显示连接状态。
  ipcMain.on('game-menu-controller-status', function (e, value) {
    const gw = findByWcId(e.sender.id);
    if (!gw || !gw.win || gw.win.isDestroyed()) return;
    const status = { connected: !!(value && value.connected), port: Number(value && value.port) || 0 };
    const previous = lastControllerState.get(e.sender.id);
    if (previous !== status.connected && typeof logDailyAgent === 'function') {
      logDailyAgent('client.controller-status', { connected: status.connected, port: status.port });
    }
    lastControllerState.set(e.sender.id, status.connected);
    try { gw.win.webContents.send('game-menu-controller-status', status); } catch (err) { /* ignore */ }
  });

  // 仅转发检索/模型的摘要状态，不回传题目正文或 API Key。
  ipcMain.on('game-agent-status', function (e, value) {
    const gw = findByWcId(e.sender.id);
    if (!gw || !gw.win || gw.win.isDestroyed()) return;
    const status = {
      kind: value && (value.kind === 'quiz' || value.kind === 'pk') ? value.kind : 'hide',
      requestId: String(value && value.requestId || '').slice(0, 100),
      action: value && ['learn', 'bridge', 'plan', 'adjust', 'act', 'finish', 'command'].indexOf(value.action) >= 0
        ? value.action : 'resolve',
      ok: !!(value && value.ok),
      source: String(value && value.source || '').slice(0, 20),
      phase: String(value && value.phase || '').slice(0, 20),
      attack: String(value && value.attack || '').slice(0, 10),
      style: String(value && value.style || '').slice(0, 12),
      matchup: String(value && value.matchup || '').slice(0, 40),
      answerIndex: Number(value && value.answerIndex) || 0,
      recordCount: Number(value && value.recordCount) || 0,
      error: String(value && value.error || '').slice(0, 100)
    };
    if (typeof logDailyAgent === 'function' && status.action !== 'command') logDailyAgent('client.agent-status', status);
    try { gw.win.webContents.send('game-menu-agent-status', status); } catch (err) { /* ignore */ }
  });

  ipcMain.on('game-daily-log', function (e, message) {
    const gw = findByWcId(e.sender.id);
    if (!gw || !gw.win || gw.win.isDestroyed()) return;
    const text = String(message || '').slice(0, 400);
    gw.log('[daily-trace] ' + text);
    if (typeof logDailyAgent === 'function') logDailyAgent('client.hook-trace', { message: text });
  });
}

module.exports = { register: register, ALLOWED: ALLOWED };
