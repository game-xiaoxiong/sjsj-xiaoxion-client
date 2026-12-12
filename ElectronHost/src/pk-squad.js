'use strict';

// 小队协同（M5）：多账号组队时的目标分配与站位建议。
//
// 校场 1v1 是单人对战，本模块面向组队 PvE（副本/战魂殿）以及后续多客户端编排：
// 输入各成员的战场摘要，输出统一的目标分配与角色，避免"各打各的"。
//
// 输入 members: [{
//   id, hpPct, x, y,                 // 成员自身
//   targets: [{ id, hpPct, threat, distance }]  // 可见目标（威胁 0~1）
// }]
// 输出 assignments: [{ id, target, role, focus, reason }]
//   role: 'control' | 'damage' | 'tank'
//   focus: true 表示本轮集火目标

function num(value, fallback) {
  const n = Number(value);
  return Number.isFinite(n) ? n : fallback;
}

function clamp01(value) {
  const n = num(value, 0);
  return Math.max(0, Math.min(1, n));
}

// 目标威胁分：残血优先、威胁高优先、距离近优先。
function targetScore(target, focusId) {
  const hp = clamp01(num(target.hpPct, 100) / 100);
  const threat = clamp01(num(target.threat, 0.5));
  const distance = Math.max(0, num(target.distance, 300));
  let score = (1 - hp) * 2 + threat * 1.5 - distance / 1000;
  if (focusId != null && String(target.id) === String(focusId)) score += 1.0;
  return score;
}

function createPKSquad(options) {
  const settings = options || {};

  // 选择集火目标：所有可见目标里综合分最高者。
  function chooseFocus(members) {
    const seen = new Map();
    members.forEach(function (member) {
      (member.targets || []).forEach(function (target) {
        if (target.id == null) return;
        const key = String(target.id);
        if (!seen.has(key)) seen.set(key, target);
      });
    });
    let best = null, bestScore = -Infinity;
    seen.forEach(function (target) {
      const score = targetScore(target, null);
      if (score > bestScore) { bestScore = score; best = target; }
    });
    return best;
  }

  // 角色分配：生存压力大或威胁高的成员先控，其余输出；血量最厚的担任坦克位。
  function assign(members) {
    const list = Array.isArray(members) ? members.filter(function (m) { return m && m.targets && m.targets.length; }) : [];
    if (!list.length) return [];
    const focus = chooseFocus(list);
    const focusId = focus ? focus.id : null;
    // 血量最高者拿坦克位，其余按血量从低到高排控制/输出。
    const byHp = list.slice().sort(function (a, b) { return num(a.hpPct, 100) - num(b.hpPct, 100); });
    const roles = new Map();
    if (settings.tank !== false && byHp.length >= 3) {
      const tank = byHp[byHp.length - 1];
      roles.set(String(tank.id), 'tank');
    }
    let controlAssigned = false;
    list.forEach(function (member) {
      const key = String(member.id);
      if (roles.has(key)) return;
      if (!controlAssigned) {
        roles.set(key, 'control');
        controlAssigned = true;
      } else {
        roles.set(key, 'damage');
      }
    });
    return list.map(function (member) {
      const own = member.targets.slice().sort(function (a, b) { return targetScore(b, focusId) - targetScore(a, focusId); });
      const primary = own[0];
      const atFocus = focusId != null && primary && String(primary.id) === String(focusId);
      return {
        id: member.id,
        target: primary ? primary.id : null,
        role: roles.get(String(member.id)) || 'damage',
        focus: !!atFocus,
        reason: atFocus ? '集火当前最脆弱/最高威胁目标' : '就近压制，避免目标重叠'
      };
    });
  }

  // 站位建议：成员之间保持最小间距，避免被范围技能一起命中。
  function spacing(members, minDistance) {
    const min = Math.max(0, num(minDistance, 120));
    const list = Array.isArray(members) ? members : [];
    const hints = [];
    for (let i = 0; i < list.length; i++) {
      let nearest = null, nearestDistance = Infinity;
      for (let j = 0; j < list.length; j++) {
        if (i === j) continue;
        const dx = num(list[i].x, 0) - num(list[j].x, 0);
        const dy = num(list[i].y, 0) - num(list[j].y, 0);
        const distance = Math.hypot(dx, dy);
        if (distance < nearestDistance) { nearestDistance = distance; nearest = list[j]; }
      }
      const tooClose = nearest != null && nearestDistance < min;
      hints.push({
        id: list[i].id,
        nearest: nearest ? nearest.id : null,
        distance: Math.round(nearestDistance === Infinity ? 0 : nearestDistance),
        move: tooClose ? (num(list[i].x, 0) >= num(nearest.x, 0) ? 'right' : 'left') : null,
        reason: tooClose ? '与队友过近，横向拉开' : '间距合理'
      });
    }
    return hints;
  }

  return { assign: assign, spacing: spacing, chooseFocus: chooseFocus };
}

module.exports = { createPKSquad: createPKSquad };
