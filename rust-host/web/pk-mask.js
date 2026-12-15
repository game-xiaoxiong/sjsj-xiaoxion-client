'use strict';

// 校场 PK 动作掩码（与规则大脑、Hook 执行器、后续 Python 策略共用一套判定）。
//
// 输入是紧凑观测 v1（src/pk-obs.js），输出每个动作是否可用：
//   mv  四向移动（用局部可走性判断，探测距离与 Hook applyPKAIDecision 一致：x±24, y±18）
//   j   J 普攻（Y 对齐且在 J 距离内）
//   kj  K+J 远距普攻（Y 对齐且在 KJ 距离内）
//   sk  1~6 号技能槽（已就绪且够得着）
//
// Hook 执行器仍保留自己的范围/冷却/碰撞校验（纵深防御），这里的作用是：
//   1) 训练与上线用同一套掩码，避免"学到的动作线上发不出去"；
//   2) 桥在注入前做一次校验，越权动作降级为等待并计数。
const Y_TOLERANCE = 12;
const STEP_X = 24;
const STEP_Y = 18;
const NEUTRAL = { moveX: 0, moveY: 0, attack: 'wait', skillSlot: 0 };

function num(value, fallback) {
  const n = Number(value);
  return Number.isFinite(n) ? n : fallback;
}

// 局部可走性：未知（越界/无网格）按可走处理，与 Hook 的 gridFree 一致。
function walkable(grid, meX, meY, worldX, worldY) {
  if (!grid || !Array.isArray(grid.r) || !Array.isArray(grid.c)) return true;
  const cw = num(grid.c[0], 0), ch = num(grid.c[1], 0);
  if (cw <= 0 || ch <= 0) return true;
  const cx = Math.floor(num(meX, 0) / cw), cy = Math.floor(num(meY, 0) / ch);
  const gx = Math.floor(num(worldX, 0) / cw) - cx + 2;
  const gy = Math.floor(num(worldY, 0) / ch) - cy + 2;
  const row = grid.r[gy];
  if (typeof row !== 'string' || gx < 0 || gx >= row.length) return true;
  return row.charAt(gx) !== '1';
}

function mask(c) {
  const empty = { mv: { up: false, down: false, left: false, right: false },
    j: false, kj: false, sk: { 1: false, 2: false, 3: false, 4: false, 5: false, 6: false } };
  if (!c || !Array.isArray(c.me) || !Array.isArray(c.en)) return empty;
  const x = num(c.me[2], 0), y = num(c.me[3], 0);
  const ax = Math.abs(num(c.en[0], 0)), ay = Math.abs(num(c.en[1], 0));
  const jRange = num(c.k && c.k[0], 45), kjRange = num(c.k && c.k[1], 120);
  const grid = c.g;
  const result = {
    mv: {
      up: walkable(grid, x, y, x, y - STEP_Y),
      down: walkable(grid, x, y, x, y + STEP_Y),
      left: walkable(grid, x, y, x - STEP_X, y),
      right: walkable(grid, x, y, x + STEP_X, y)
    },
    j: false, kj: false, sk: { 1: false, 2: false, 3: false, 4: false, 5: false, 6: false }
  };
  const aligned = ay <= Y_TOLERANCE;
  result.j = aligned && ax <= jRange + Y_TOLERANCE;
  result.kj = aligned && ax <= kjRange;
  (Array.isArray(c.rd) ? c.rd : []).forEach(function (s) {
    const slot = Number(s && s[0]);
    if (!Number.isInteger(slot) || slot < 1 || slot > 6) return;
    const method = Number(s[1]) || 0;
    const reach = num(s[2], 0), ry = num(s[3], 0);
    let ok = false;
    if (method === 2) ok = reach > 0 && ax * ax + ay * ay < reach * reach * 0.7;
    else if (method === 1) ok = ax < reach - 12 && ay < Math.max(12, ry);
    else ok = ax < 100 && ay < 30;
    if (ok) result.sk[slot] = true;
  });
  return result;
}

// 动作是否落在掩码内。action 与 Hook 的白名单一致：{moveX, moveY, attack, skillSlot}。
function allowed(m, action) {
  if (!m || !action) return false;
  const dx = num(action.moveX, 0), dy = num(action.moveY, 0);
  if (dx < -1 || dx > 1 || dy < -1 || dy > 1) return false;
  if (dx < 0 && !m.mv.left) return false;
  if (dx > 0 && !m.mv.right) return false;
  if (dy < 0 && !m.mv.up) return false;
  if (dy > 0 && !m.mv.down) return false;
  const attack = String(action.attack || 'wait');
  if (attack === 'wait') return true;
  if (attack === 'j') return !!m.j;
  if (attack === 'kj') return !!m.kj;
  if (attack === 'skill') {
    const slot = Number(action.skillSlot);
    return Number.isInteger(slot) && slot >= 1 && slot <= 6 && !!m.sk[slot];
  }
  return false;
}

// 被拒绝的原因（日志/统计用）。
function rejectReason(m, action) {
  if (allowed(m, action)) return '';
  if (!m || !action) return 'no-action';
  const dx = num(action.moveX, 0), dy = num(action.moveY, 0);
  if (dx < 0 && !m.mv.left) return 'wall-left';
  if (dx > 0 && !m.mv.right) return 'wall-right';
  if (dy < 0 && !m.mv.up) return 'wall-up';
  if (dy > 0 && !m.mv.down) return 'wall-down';
  const attack = String(action.attack || 'wait');
  if (attack === 'j') return 'j-out-of-range';
  if (attack === 'kj') return 'kj-out-of-range';
  if (attack === 'skill') return 'skill-' + (Number(action.skillSlot) || '?') + '-unavailable';
  return 'attack-' + attack;
}

function neutral() { return Object.assign({}, NEUTRAL); }

module.exports = { mask: mask, allowed: allowed, rejectReason: rejectReason, neutral: neutral, Y_TOLERANCE: Y_TOLERANCE };
