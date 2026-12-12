"""行为克隆：从模拟示范或真实回放训练 13 动作策略，导出 JS 可推理的 JSON。

数据来源：
- `pk_ai.pk_sim --generate` 生成的 JSONL（x/a/r/d/mk）；
- 真服回放 `data/pk-replay/<日期>/*.jsonl`（o/a），用 `--from-replay` 导入。

模型：55 → 64 → 13，tanh 隐层 + softmax；与 JS `src/pk-policy.js` 的推理完全一致。
"""
import argparse
import json
import math
import random
import tempfile
from pathlib import Path

import numpy as np

from . import pk_actions, pk_features, pk_sim

POLICY_VERSION = 1


def load_dataset(path):
    xs, ys, keys = [], [], []
    with open(path, 'r', encoding='utf-8') as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            row = json.loads(line)
            features = row.get('x')
            action = row.get('a')
            if not isinstance(features, list) or len(features) != pk_features.V3_FEATURE_SIZE:
                continue
            if not isinstance(action, int) or not (0 <= action < len(pk_actions.ACTIONS)):
                continue
            xs.append(features)
            ys.append(action)
            keys.append(str(row.get('mk') or 'default'))
    return np.asarray(xs, dtype=np.float32), np.asarray(ys, dtype=np.int64), keys


def rows_from_replay(directory):
    """把真服回放转成训练行（紧凑观测 → 特征，动作元组 → 动作索引）。"""
    rows = []
    for path in sorted(Path(directory).glob('*/*.jsonl')):
        try:
            lines = path.read_text(encoding='utf-8').splitlines()
        except OSError:
            continue
        for line in lines:
            line = line.strip()
            if not line:
                continue
            try:
                row = json.loads(line)
            except ValueError:
                continue
            compact = row.get('o')
            action = row.get('a')
            if not isinstance(compact, dict) or not isinstance(action, list) or len(action) != 4:
                continue
            index = pk_actions.index_of(action[0], action[1], action[2], action[3])
            rows.append({'x': pk_features.features(compact), 'a': index,
                         'mk': str(compact.get('mk') or path.stem), 's': 'replay'})
    return rows


def split(xs, ys, keys, validation=0.2, seed=1):
    unique = sorted(set(keys))
    rng = random.Random(seed)
    rng.shuffle(unique)
    holdout = set(unique[:max(1, int(len(unique) * validation))]) if len(unique) > 1 else set()
    train_idx, val_idx = [], []
    for index, key in enumerate(keys):
        (val_idx if key in holdout else train_idx).append(index)
    if not val_idx:
        cut = max(1, int(len(xs) * 0.8))
        train_idx, val_idx = list(range(cut)), list(range(cut, len(xs))) or [0]
    return (xs[train_idx], ys[train_idx]), (xs[val_idx], ys[val_idx])


def init_mlp(input_size, hidden, outputs, seed=1):
    rng = np.random.default_rng(seed)
    scale = lambda fan_in: math.sqrt(2.0 / max(1, fan_in))
    return [
        {'w': rng.normal(0, scale(input_size), (hidden, input_size)).astype(np.float32),
         'b': np.zeros(hidden, dtype=np.float32)},
        {'w': rng.normal(0, scale(hidden), (outputs, hidden)).astype(np.float32),
         'b': np.zeros(outputs, dtype=np.float32)}
    ]


def forward(layers, batch):
    hidden = np.tanh(batch @ layers[0]['w'].T + layers[0]['b'])
    logits = hidden @ layers[1]['w'].T + layers[1]['b']
    return hidden, logits


def softmax(logits):
    shifted = logits - logits.max(axis=1, keepdims=True)
    exps = np.exp(shifted)
    return exps / exps.sum(axis=1, keepdims=True)


class Adam:
    def __init__(self, params, lr=1e-3, beta1=0.9, beta2=0.999, eps=1e-8):
        self.lr, self.beta1, self.beta2, self.eps = lr, beta1, beta2, eps
        self.m = [np.zeros_like(p) for p in params]
        self.v = [np.zeros_like(p) for p in params]
        self.t = 0
        self.params = params

    def step(self, grads):
        self.t += 1
        for index, (param, grad) in enumerate(zip(self.params, grads)):
            self.m[index] = self.beta1 * self.m[index] + (1 - self.beta1) * grad
            self.v[index] = self.beta2 * self.v[index] + (1 - self.beta2) * (grad * grad)
            m_hat = self.m[index] / (1 - self.beta1 ** self.t)
            v_hat = self.v[index] / (1 - self.beta2 ** self.t)
            param -= self.lr * m_hat / (np.sqrt(v_hat) + self.eps)


def accuracy(layers, xs, ys):
    if len(xs) == 0:
        return 0.0
    _, logits = forward(layers, xs)
    return float((logits.argmax(axis=1) == ys).mean())


def train(xs, ys, keys, epochs=40, hidden=64, batch=256, lr=1e-3, seed=1, verbose=False):
    (train_x, train_y), (val_x, val_y) = split(xs, ys, keys, seed=seed)
    layers = init_mlp(pk_features.V3_FEATURE_SIZE, hidden, len(pk_actions.ACTIONS), seed=seed)
    params = [layers[0]['w'], layers[0]['b'], layers[1]['w'], layers[1]['b']]
    optimizer = Adam(params, lr=lr)
    rng = np.random.default_rng(seed)
    best = {'accuracy': -1.0, 'layers': None, 'epoch': 0}
    for epoch in range(1, epochs + 1):
        order = rng.permutation(len(train_x))
        for start in range(0, len(order), batch):
            index = order[start:start + batch]
            xb, yb = train_x[index], train_y[index]
            hidden_out, logits = forward(layers, xb)
            probs = softmax(logits)
            probs[np.arange(len(yb)), yb] -= 1.0
            probs /= len(yb)
            grad_w2 = probs.T @ hidden_out + 1e-4 * layers[1]['w']
            grad_b2 = probs.sum(axis=0)
            hidden_grad = (probs @ layers[1]['w']) * (1 - hidden_out * hidden_out)
            grad_w1 = hidden_grad.T @ xb + 1e-4 * layers[0]['w']
            grad_b1 = hidden_grad.sum(axis=0)
            optimizer.step([grad_w1.astype(np.float32), grad_b1.astype(np.float32),
                            grad_w2.astype(np.float32), grad_b2.astype(np.float32)])
        val_accuracy = accuracy(layers, val_x, val_y)
        if val_accuracy > best['accuracy']:
            best = {'accuracy': val_accuracy, 'epoch': epoch,
                    'layers': [{'w': layers[0]['w'].copy(), 'b': layers[0]['b'].copy()},
                               {'w': layers[1]['w'].copy(), 'b': layers[1]['b'].copy()}]}
        if verbose and epoch % 10 == 0:
            print('[pk_bc] epoch %d val=%.3f train=%.3f' % (epoch, val_accuracy,
                  accuracy(layers, train_x, train_y)))
    export_layers = best['layers'] or layers
    return {
        'layers': export_layers,
        'accuracy': accuracy(export_layers, val_x, val_y),
        'trainAccuracy': accuracy(export_layers, train_x, train_y),
        'samples': int(len(xs)),
        'valSamples': int(len(val_x)),
        'epoch': best['epoch'],
        'hidden': hidden
    }


def export_policy(result, path, metadata=None):
    payload = {
        'version': POLICY_VERSION,
        'featureVersion': pk_features.FEATURE_VERSION,
        'actionVersion': pk_actions.ACTION_VERSION,
        'kind': (metadata or {}).get('kind', 'bc'),
        'actions': list(pk_actions.ACTIONS),
        'input': pk_features.V3_FEATURE_SIZE,
        'hidden': result['hidden'],
        'threshold': float((metadata or {}).get('threshold', 0.5)),
        'layers': [
            {'w': layer['w'].round(6).tolist(), 'b': layer['b'].round(6).tolist()}
            for layer in result['layers']
        ],
        'metadata': dict(metadata or {}, accuracy=round(result['accuracy'], 4),
                         trainAccuracy=round(result['trainAccuracy'], 4),
                         samples=result['samples'], valSamples=result['valSamples'],
                         epoch=result['epoch'])
    }
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    Path(path).write_text(json.dumps(payload, ensure_ascii=False), encoding='utf-8')
    return path


def selftest():
    with tempfile.TemporaryDirectory() as directory:
        dataset = Path(directory) / 'sim.jsonl'
        report = pk_sim.generate(24, dataset, seed=11)
        assert report['rows'] > 400
        xs, ys, keys = load_dataset(dataset)
        assert len(xs) == report['rows'] and len(set(ys)) > 1
        result = train(xs, ys, keys, epochs=80, seed=3)
        assert result['accuracy'] >= 0.2, result
        policy_path = export_policy(result, Path(directory) / 'policy.json',
                                    {'kind': 'bc', 'source': 'sim-selftest', 'threshold': 0.0})
        payload = json.loads(Path(policy_path).read_text(encoding='utf-8'))
        assert len(payload['layers']) == 2 and payload['input'] == pk_features.V3_FEATURE_SIZE
        assert len(payload['layers'][1]['w']) == len(pk_actions.ACTIONS)
        policy = pk_sim.NeuralPolicy(payload)
        evaluated = pk_sim.evaluate(pk_sim.KB(), policy, matches=5, seed=21)
        assert evaluated['matches'] == 5
        # 真服回放导入路径：构造两行回放，动作元组应被正确映射。
        replay_dir = Path(directory) / 'replay' / '20260101'
        replay_dir.mkdir(parents=True)
        match = pk_sim.Match(pk_sim.KB(), seed=2)
        compact = match.compact_for(match.me, match.enemy)
        (replay_dir / 'm.jsonl').write_text(json.dumps({'o': compact, 'a': [1, 0, 'wait', 0], 's': 'rule', 'i': ''}) + '\n',
                                            encoding='utf-8')
        imported = rows_from_replay(Path(directory) / 'replay')
        assert imported and imported[0]['a'] == pk_actions.index_of(1, 0, 'wait', 0)
        print('[pk_bc] OK accuracy=%.3f samples=%d evalWin=%.1f%%'
              % (result['accuracy'], result['samples'], evaluated['winRate']))


def main(argv=None):
    parser = argparse.ArgumentParser(description='校场 PK 行为克隆')
    parser.add_argument('--selftest', action='store_true')
    parser.add_argument('--data')
    parser.add_argument('--from-replay')
    parser.add_argument('--out', default='data/pk-policy.json')
    parser.add_argument('--epochs', type=int, default=40)
    parser.add_argument('--hidden', type=int, default=64)
    parser.add_argument('--threshold', type=float, default=0.5)
    parser.add_argument('--eval', action='store_true')
    parser.add_argument('--matches', type=int, default=20)
    parser.add_argument('--seed', type=int, default=1)
    args = parser.parse_args(argv)
    if args.selftest:
        selftest()
        return 0
    if not args.data and not args.from_replay:
        parser.error('需要 --data 或 --from-replay')
    rows = []
    if args.from_replay:
        rows.extend(rows_from_replay(args.from_replay))
    if args.data:
        with open(args.data, 'r', encoding='utf-8') as handle:
            for line in handle:
                line = line.strip()
                if line:
                    rows.append(json.loads(line))
    if not rows:
        raise SystemExit('没有可用训练数据')
    keys = [str(row.get('mk') or 'default') for row in rows]
    xs = np.asarray([row['x'] for row in rows], dtype=np.float32)
    ys = np.asarray([row['a'] for row in rows], dtype=np.int64)
    result = train(xs, ys, keys, epochs=args.epochs, hidden=args.hidden, seed=args.seed, verbose=True)
    path = export_policy(result, args.out, {'kind': 'bc', 'source': args.data or args.from_replay,
                                            'threshold': args.threshold})
    report = {'policy': str(path), 'accuracy': round(result['accuracy'], 4),
              'samples': result['samples'], 'valSamples': result['valSamples']}
    if args.eval:
        policy = pk_sim.NeuralPolicy(json.loads(Path(path).read_text(encoding='utf-8')))
        report['eval'] = pk_sim.evaluate(pk_sim.KB(), policy, matches=args.matches, seed=args.seed)
    print(json.dumps(report, ensure_ascii=False))
    return 0


if __name__ == '__main__':
    import sys
    sys.exit(main())
