'use strict';

// 校场 PK 策略推理（BC/PPO 共用）。
//
// 策略文件 data/pk-policy.json 由 pk_ai/pk_bc.py 或 pk_ai/pk_ppo.py 导出：
//   {version, featureVersion, actionVersion, kind, actions, input, hidden,
//    threshold, layers:[{w:[[...]], b:[...]}], metadata}
// 前向：tanh(x·W1+b1) → … → logits；只在动作掩码允许的动作里取最大。
// 特征与 Python 端共用 pk-obs.features（v2，43 维）。
const pkObs = require('./pk-obs');
const pkMask = require('./pk-mask');

const ACTION_VERSION = 1;
const ACTIONS = ['wait', 'up', 'down', 'left', 'right', 'j', 'kj',
  'skill1', 'skill2', 'skill3', 'skill4', 'skill5', 'skill6'];

function num(value, fallback) {
  const n = Number(value);
  return Number.isFinite(n) ? n : fallback;
}

function actionTuple(index) {
  const name = ACTIONS[index] || 'wait';
  if (name === 'up') return { moveX: 0, moveY: -1, attack: 'wait', skillSlot: 0 };
  if (name === 'down') return { moveX: 0, moveY: 1, attack: 'wait', skillSlot: 0 };
  if (name === 'left') return { moveX: -1, moveY: 0, attack: 'wait', skillSlot: 0 };
  if (name === 'right') return { moveX: 1, moveY: 0, attack: 'wait', skillSlot: 0 };
  if (name === 'j') return { moveX: 0, moveY: 0, attack: 'j', skillSlot: 0 };
  if (name === 'kj') return { moveX: 0, moveY: 0, attack: 'kj', skillSlot: 0 };
  if (name.indexOf('skill') === 0) {
    return { moveX: 0, moveY: 0, attack: 'skill', skillSlot: Number(name.slice(5)) || 0 };
  }
  return { moveX: 0, moveY: 0, attack: 'wait', skillSlot: 0 };
}

function allowedIndices(mask) {
  const allowed = new Array(ACTIONS.length).fill(false);
  allowed[0] = true;
  allowed[1] = !!(mask && mask.mv && mask.mv.up);
  allowed[2] = !!(mask && mask.mv && mask.mv.down);
  allowed[3] = !!(mask && mask.mv && mask.mv.left);
  allowed[4] = !!(mask && mask.mv && mask.mv.right);
  allowed[5] = !!(mask && mask.j);
  allowed[6] = !!(mask && mask.kj);
  for (let slot = 1; slot <= 6; slot++) {
    allowed[6 + slot] = !!(mask && mask.sk && mask.sk[slot]);
  }
  return allowed;
}

function validLayers(layers, input, outputs) {
  if (!Array.isArray(layers) || !layers.length) return false;
  let width = input;
  for (let i = 0; i < layers.length; i++) {
    const layer = layers[i];
    if (!layer || !Array.isArray(layer.w) || !Array.isArray(layer.b)) return false;
    if (layer.w.length !== layer.b.length) return false;
    const out = layer.w.length;
    for (let r = 0; r < out; r++) {
      if (!Array.isArray(layer.w[r]) || layer.w[r].length !== width) return false;
      if (!layer.w[r].every(function (v) { return Number.isFinite(Number(v)); })) return false;
    }
    if (!layer.b.every(function (v) { return Number.isFinite(Number(v)); })) return false;
    width = out;
  }
  return width === outputs;
}

// 校验并包装导出文件；版本不匹配返回 null（不能拿错特征维度的权重硬跑）。
function createPolicy(payload) {
  if (!payload || typeof payload !== 'object') return null;
  if (Number(payload.version) !== 1) return null;
  if (Number(payload.featureVersion) !== pkObs.FEATURE_VERSION) return null;
  if (Number(payload.actionVersion) !== ACTION_VERSION) return null;
  if (!Array.isArray(payload.actions) || payload.actions.join(',') !== ACTIONS.join(',')) return null;
  if (Number(payload.input) !== pkObs.FEATURE_SIZE) return null;
  if (!validLayers(payload.layers, pkObs.FEATURE_SIZE, ACTIONS.length)) return null;
  return {
    kind: String(payload.kind || 'bc'),
    threshold: num(payload.threshold, 0.5),
    layers: payload.layers.map(function (layer) {
      return { w: layer.w.map(function (row) { return row.map(Number); }), b: layer.b.map(Number) };
    }),
    metadata: payload.metadata && typeof payload.metadata === 'object' ? payload.metadata : {},
    raw: payload
  };
}

function logits(policy, values) {
  let current = values;
  for (let i = 0; i < policy.layers.length; i++) {
    const layer = policy.layers[i];
    const next = new Array(layer.w.length);
    for (let r = 0; r < layer.w.length; r++) {
      const row = layer.w[r];
      let sum = layer.b[r];
      for (let c = 0; c < row.length; c++) sum += row[c] * current[c];
      next[r] = i === policy.layers.length - 1 ? sum : Math.tanh(sum);
    }
    current = next;
  }
  return current;
}

function softmax(values) {
  const peak = Math.max.apply(null, values);
  const exps = values.map(function (v) { return Math.exp(v - peak); });
  const total = exps.reduce(function (a, b) { return a + b; }, 0) || 1;
  return exps.map(function (v) { return v / total; });
}

// 在掩码允许的动作里选最大；threshold>0 时置信度不足返回 null（交给规则兜底）。
function pick(policy, compact, mask, threshold) {
  if (!policy) return null;
  const allowed = allowedIndices(mask || pkMask.mask(compact));
  const scores = logits(policy, pkObs.features(compact));
  const masked = scores.map(function (v, i) { return allowed[i] ? v : -Infinity; });
  let best = 0, bestValue = -Infinity;
  for (let i = 0; i < masked.length; i++) {
    if (masked[i] > bestValue) { best = i; bestValue = masked[i]; }
  }
  const probabilities = softmax(masked);
  const confidence = probabilities[best] || 0;
  const limit = num(threshold, 0);
  if (limit > 0 && confidence < limit) {
    return { action: actionTuple(best), index: best, confidence: confidence, accepted: false };
  }
  return { action: actionTuple(best), index: best, confidence: confidence, accepted: true };
}

module.exports = { ACTIONS: ACTIONS, ACTION_VERSION: ACTION_VERSION, actionTuple: actionTuple,
  allowedIndices: allowedIndices, createPolicy: createPolicy, logits: logits, pick: pick, softmax: softmax };
