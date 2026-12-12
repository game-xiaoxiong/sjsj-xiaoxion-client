"""PPO（numpy 实现）——在源码规则模拟器上训练 13 动作策略。

依赖只有 numpy；不引入 torch / gymnasium。策略网络与 BC 导出格式一致，
训练完可直接给 ElectronHost/src/pk-policy.js 在 JS 内推理。

用法（在 ElectronHost 目录）：
    python -m pk_ai.pk_ppo --selftest
    python -m pk_ai.pk_ppo --steps 200000 --out data/pk-policy-rl.json --envs 8
    python -m pk_ai.pk_ppo --eval data/pk-policy-rl.json --matches 50
"""
import argparse
import json
import math
import tempfile
from pathlib import Path

import numpy as np

from . import pk_actions, pk_curriculum, pk_features, pk_sim

GAMMA = 0.99
LAMBDA = 0.95
CLIP = 0.2
ENTROPY = 0.01
VALUE_COEF = 0.5
LR = 3e-4
EPOCHS = 4
MINIBATCH = 256
MAX_EPISODE_STEPS = pk_sim.MAX_MS // pk_sim.DT_MS + 5


def _xavier(rng, fan_out, fan_in):
    return rng.normal(0, math.sqrt(2.0 / max(1, fan_in)), (fan_out, fan_in)).astype(np.float32)


class ActorCritic:
    """55 → 64 → 13，与 BC 同构，便于用 BC 权重做 PPO 预热。"""

    def __init__(self, seed=1, hidden=64, init=None):
        rng = np.random.default_rng(seed)
        self.hidden = hidden
        self.w1 = _xavier(rng, hidden, pk_features.V3_FEATURE_SIZE)
        self.b1 = np.zeros(hidden, dtype=np.float32)
        self.w3 = _xavier(rng, len(pk_actions.ACTIONS), hidden) * 0.01
        self.b3 = np.zeros(len(pk_actions.ACTIONS), dtype=np.float32)
        self.wv = _xavier(rng, 1, hidden)
        self.bv = np.zeros(1, dtype=np.float32)
        if init:
            layers = init.get('layers') or []
            if (len(layers) == 2 and np.asarray(layers[0]['w']).shape == self.w1.shape
                    and np.asarray(layers[1]['w']).shape == self.w3.shape):
                self.w1 = np.asarray(layers[0]['w'], dtype=np.float32)
                self.b1 = np.asarray(layers[0]['b'], dtype=np.float32)
                self.w3 = np.asarray(layers[1]['w'], dtype=np.float32)
                self.b3 = np.asarray(layers[1]['b'], dtype=np.float32)

    def forward(self, x):
        h1 = np.tanh(x @ self.w1.T + self.b1)
        logits = h1 @ self.w3.T + self.b3
        value = (h1 @ self.wv.T + self.bv).reshape(-1)
        return h1, logits, value

    def params(self):
        return [self.w1, self.b1, self.w3, self.b3, self.wv, self.bv]

    def export(self, path, metadata=None):
        payload = {
            'version': 1, 'featureVersion': pk_features.FEATURE_VERSION,
            'actionVersion': pk_actions.ACTION_VERSION, 'kind': 'ppo',
            'actions': list(pk_actions.ACTIONS), 'input': pk_features.V3_FEATURE_SIZE,
            'hidden': self.hidden, 'threshold': 0.0,
            'layers': [
                {'w': self.w1.round(6).tolist(), 'b': self.b1.round(6).tolist()},
                {'w': self.w3.round(6).tolist(), 'b': self.b3.round(6).tolist()}
            ],
            'metadata': dict(metadata or {})
        }
        Path(path).parent.mkdir(parents=True, exist_ok=True)
        Path(path).write_text(json.dumps(payload, ensure_ascii=False), encoding='utf-8')
        return path


class Adam:
    def __init__(self, params, lr=LR):
        self.params = params
        self.lr = lr
        self.m = [np.zeros_like(p) for p in params]
        self.v = [np.zeros_like(p) for p in params]
        self.t = 0

    def step(self, grads):
        self.t += 1
        for index, (param, grad) in enumerate(zip(self.params, grads)):
            self.m[index] = 0.9 * self.m[index] + 0.1 * grad
            self.v[index] = 0.999 * self.v[index] + 0.001 * (grad * grad)
            m_hat = self.m[index] / (1 - 0.9 ** self.t)
            v_hat = self.v[index] / (1 - 0.999 ** self.t)
            param -= self.lr * m_hat / (np.sqrt(v_hat) + 1e-8)


def masked_probs(logits, mask):
    values = np.where(mask, logits, -1e9)
    values = values - values.max(axis=-1, keepdims=True)
    exps = np.exp(values)
    return exps / exps.sum(axis=-1, keepdims=True)


def sample_action(probs, rng):
    cumulative = np.cumsum(probs)
    return int(np.searchsorted(cumulative, rng.random(), side='right'))


class RLPolicy:
    def __init__(self, model):
        self.model = model

    def choose(self, match, fighter, other):
        compact = match.compact_for(fighter, other)
        allowed = pk_actions.mask_allowed(compact)
        mask = np.asarray([allowed], dtype=bool)
        _, logits, _ = self.model.forward(np.asarray([pk_features.features(compact)], dtype=np.float32))
        probs = masked_probs(logits, mask)[0]
        return int(np.argmax(probs))


def _gae(rewards, values, dones, last_value):
    advantages = np.zeros(len(rewards), dtype=np.float32)
    running = 0.0
    for index in range(len(rewards) - 1, -1, -1):
        next_value = last_value if index == len(rewards) - 1 else values[index + 1]
        nonterminal = 0.0 if dones[index] else 1.0
        delta = rewards[index] + GAMMA * next_value * nonterminal - values[index]
        running = delta + GAMMA * LAMBDA * nonterminal * running
        advantages[index] = running
    return advantages


def collect(model, envs, rng, steps, opponent_scale=1.0):
    """在若干并行环境上采样，返回 PPO 需要的批次。"""
    obs, acts, logps, values, rewards, dones, masks = [], [], [], [], [], [], []
    matches = [pk_sim.Match(pk_sim.KB(), seed=int(rng.integers(0, 10 ** 6)),
                            opponent_scale=opponent_scale) for _ in range(envs)]
    for _ in range(steps):
        batch_features = np.asarray([match.features() for match in matches], dtype=np.float32)
        batch_mask = np.asarray([match.allowed() for match in matches], dtype=bool)
        _, logits, value = model.forward(batch_features)
        probs = masked_probs(logits, batch_mask)
        for index, match in enumerate(matches):
            action = sample_action(probs[index], rng)
            logps.append(math.log(float(probs[index][action]) + 1e-8))
            values.append(float(value[index]))
            obs.append(batch_features[index])
            acts.append(action)
            masks.append(batch_mask[index])
            _, reward, done, info = match.step(action)
            rewards.append(float(reward))
            dones.append(bool(done))
            if done or match.now >= pk_sim.MAX_MS:
                matches[index] = pk_sim.Match(pk_sim.KB(), seed=int(rng.integers(0, 10 ** 6)),
                                                opponent_scale=opponent_scale)
    # 用最后一批观测的价值做 bootstrap。
    last_features = np.asarray([match.features() for match in matches], dtype=np.float32)
    _, _, last_values = model.forward(last_features)
    obs = np.asarray(obs, dtype=np.float32)
    acts = np.asarray(acts, dtype=np.int64)
    logps = np.asarray(logps, dtype=np.float32)
    values = np.asarray(values, dtype=np.float32)
    rewards = np.asarray(rewards, dtype=np.float32)
    dones = np.asarray(dones, dtype=bool)
    masks = np.asarray(masks, dtype=bool)
    # 采样是“按步交错”的：第 t 步依次记录 env0..envN，所以每个 env 的轨迹
    # 在数组里等距分布。按 env 分组计算 GAE。
    total = steps * envs
    advantages = np.zeros(total, dtype=np.float32)
    for env in range(envs):
        index = np.arange(env, total, envs)
        advantages[index] = _gae(rewards[index], values[index], dones[index],
                                 float(last_values[env]))
    return obs, acts, logps, values, rewards, dones, masks, advantages


def update(model, optimizer, batch, epochs=EPOCHS, minibatch=MINIBATCH, seed=1):
    obs, acts, logps, values, _rewards, _dones, masks, raw_advantages = batch
    # 价值目标必须在归一化之前计算：returns = GAE + 旧价值。
    returns = raw_advantages + values
    advantages = (raw_advantages - raw_advantages.mean()) / (raw_advantages.std() + 1e-8)
    rng = np.random.default_rng(seed)
    total_policy = total_value = 0.0
    for _ in range(epochs):
        order = rng.permutation(len(obs))
        for start in range(0, len(order), minibatch):
            index = order[start:start + minibatch]
            x = obs[index]
            mb_actions = acts[index]
            mb_old_logp = logps[index]
            mb_adv = advantages[index]
            mb_returns = returns[index]
            mb_mask = masks[index]
            h1, logits, value = model.forward(x)
            probs = masked_probs(logits, mb_mask)
            logp = np.log(probs[np.arange(len(index)), mb_actions] + 1e-8)
            ratio = np.exp(logp - mb_old_logp)
            clipped = np.clip(ratio, 1 - CLIP, 1 + CLIP)
            unclipped_adv = ratio * mb_adv
            clipped_adv = clipped * mb_adv
            surrogate = np.minimum(unclipped_adv, clipped_adv)
            active = (mb_adv > 0).astype(np.float32)
            # 活跃样本：A>0 且 ratio<1+eps，或 A<0 且 ratio>1-eps。
            active = ((mb_adv > 0) & (ratio < 1 + CLIP)) | ((mb_adv < 0) & (ratio > 1 - CLIP))
            weight = np.where(active, mb_adv * ratio, 0.0).astype(np.float32) / len(index)
            onehot = np.zeros_like(probs)
            onehot[np.arange(len(index)), mb_actions] = 1.0
            entropy = -(probs * np.log(probs + 1e-8)).sum(axis=1, keepdims=True)
            # 最小化 -surrogate：d(-J)/dlogits = weight*(p-onehot)。
            dlogits = weight[:, None] * (probs - onehot)
            dlogits += ENTROPY / len(index) * (probs * (np.log(probs + 1e-8) + entropy))
            # 被掩码动作不应有梯度。
            dlogits = np.where(mb_mask, dlogits, 0.0)
            dvalue = VALUE_COEF * (value - mb_returns) / len(index)
            dw3 = dlogits.T @ h1
            db3 = dlogits.sum(axis=0)
            dh1 = dlogits @ model.w3
            dwv = (dvalue[:, None] * h1).sum(axis=0, keepdims=True)
            dbv = np.asarray([dvalue.sum()], dtype=np.float32)
            dh1 = dh1 + dvalue[:, None] * model.wv
            dh1 *= (1 - h1 * h1)
            dw1 = dh1.T @ x
            db1 = dh1.sum(axis=0)
            grads = [d + 1e-4 * p for d, p in zip([dw1, db1, dw3, db3, dwv, dbv], model.params())]
            optimizer.step([g.astype(np.float32) for g in grads])
            total_policy += float(-surrogate.mean())
            total_value += float(0.5 * ((value - mb_returns) ** 2).mean())
    return {'policyLoss': round(total_policy, 4), 'valueLoss': round(total_value, 4)}


def train(steps=4096, envs=4, seed=1, out=None, eval_matches=10, verbose=True, init=None,
          use_curriculum=True):
    rng = np.random.default_rng(seed)
    model = ActorCritic(seed=seed, init=init)
    optimizer = Adam(model.params())
    curriculum = pk_curriculum.Curriculum() if use_curriculum else None
    history = []
    stages = {}
    done_steps = 0
    iteration = 0
    while done_steps < steps:
        count = min(1024, steps - done_steps)
        scale = curriculum.scale(done_steps, steps) if curriculum else 1.0
        stage_name = curriculum.stage(done_steps, steps)[0] if curriculum else 'flat'
        stages[stage_name] = stages.get(stage_name, 0) + 1
        batch = collect(model, envs, rng, count, opponent_scale=scale)
        losses = update(model, optimizer, batch, seed=seed + iteration)
        done_steps += count * envs
        iteration += 1
        if verbose and iteration % 10 == 0:
            print('[pk_ppo] steps=%d stage=%s scale=%.1f policy=%.4f value=%.4f'
                  % (done_steps, stage_name, scale, losses['policyLoss'], losses['valueLoss']))
        history.append(losses)
    report = {'steps': done_steps, 'envs': envs, 'iterations': iteration,
              'curriculum': use_curriculum, 'stages': stages,
              'policyLoss': history[-1]['policyLoss'] if history else 0,
              'valueLoss': history[-1]['valueLoss'] if history else 0}
    if eval_matches:
        report['eval'] = pk_sim.evaluate(pk_sim.KB(), RLPolicy(model), matches=eval_matches, seed=seed + 1000)
    if out:
        export_path = model.export(out, {'source': 'sim-ppo', 'steps': done_steps,
                                         'eval': report.get('eval'), 'threshold': 0})
        report['policy'] = str(export_path)
    return report


def selftest():
    with tempfile.TemporaryDirectory() as directory:
        report = train(steps=2048, envs=4, seed=3, out=Path(directory) / 'rl.json', eval_matches=5)
        assert report['steps'] >= 2048, report
        assert math.isfinite(report['policyLoss']) and math.isfinite(report['valueLoss']), report
        payload = json.loads((Path(directory) / 'rl.json').read_text(encoding='utf-8'))
        assert payload['kind'] == 'ppo' and len(payload['layers']) == 2
        assert len(payload['layers'][-1]['w']) == len(pk_actions.ACTIONS)
        assert report['eval']['matches'] == 5
        print('[pk_ppo] OK steps=%d evalWin=%.1f%%' % (report['steps'], report['eval']['winRate']))


def main(argv=None):
    parser = argparse.ArgumentParser(description='校场 PK PPO')
    parser.add_argument('--selftest', action='store_true')
    parser.add_argument('--steps', type=int, default=200000)
    parser.add_argument('--envs', type=int, default=8)
    parser.add_argument('--seed', type=int, default=1)
    parser.add_argument('--out', default='data/pk-policy-rl.json')
    parser.add_argument('--init', help='用 BC 导出的策略文件预热')
    parser.add_argument('--eval', metavar='POLICY')
    parser.add_argument('--matches', type=int, default=50)
    parser.add_argument('--no-curriculum', action='store_true', help='关闭课程学习（固定公平对手）')
    args = parser.parse_args(argv)
    if args.selftest:
        selftest()
        return 0
    if args.eval:
        payload = json.loads(Path(args.eval).read_text(encoding='utf-8'))
        policy = pk_sim.NeuralPolicy(payload)
        print(json.dumps(pk_sim.evaluate(pk_sim.KB(), policy, matches=args.matches, seed=42), ensure_ascii=False))
        return 0
    init = None
    if args.init:
        init = json.loads(Path(args.init).read_text(encoding='utf-8'))
    report = train(steps=args.steps, envs=args.envs, seed=args.seed, out=args.out, init=init,
                   use_curriculum=not args.no_curriculum,
                   eval_matches=min(50, max(5, args.matches // 5 if args.matches else 10)))
    print(json.dumps(report, ensure_ascii=False))
    return 0


if __name__ == '__main__':
    import sys
    sys.exit(main())
