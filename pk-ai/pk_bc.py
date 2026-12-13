#!/usr/bin/env python3
"""
BC 策略推理与导出工具：加载 pk-policy.json，提供与 JS pk-policy.js 一致的前向推理。
用于离线评测、生成演示数据、对比 JS/Python 推理一致性。
"""
import json
import numpy as np
from typing import Dict, List, Any, Optional, Tuple

ACTIONS = ['wait', 'up', 'down', 'left', 'right', 'j', 'kj',
           'skill1', 'skill2', 'skill3', 'skill4', 'skill5', 'skill6']

class BCPolicy:
    def __init__(self, policy_path: str):
        with open(policy_path, 'r', encoding='utf-8') as f:
            self.raw = json.load(f)
        self._validate()
        self.layers = self.raw['layers']
        self.threshold = self.raw.get('threshold', 0.5)
        self.kind = self.raw.get('kind', 'bc')
        self.feature_version = self.raw.get('featureVersion', 3)
        self.feature_size = self.raw.get('input', 55)

    def _validate(self):
        assert self.raw.get('version') == 1
        assert self.raw.get('featureVersion') == 3
        assert self.raw.get('actionVersion') == 1
        assert self.raw.get('actions') == ACTIONS
        assert 'layers' in self.raw and len(self.raw['layers']) > 0

    def forward(self, features: np.ndarray) -> np.ndarray:
        """前向传播：tanh 激活，最后一层线性输出 logits"""
        x = features.astype(np.float32)
        for i, layer in enumerate(self.layers):
            w = np.array(layer['w'], dtype=np.float32)  # [in, out]
            b = np.array(layer['b'], dtype=np.float32)  # [out]
            x = x @ w + b
            if i < len(self.layers) - 1:
                x = np.tanh(x)
        return x  # logits [13]

    def predict(self, features: np.ndarray, mask: np.ndarray,
                threshold: Optional[float] = None) -> Tuple[int, float, bool]:
        """在掩码允许的动作中选 logits 最大；threshold>0 时置信度不足返回 fallback"""
        logits = self.forward(features)
        masked_logits = np.where(mask, logits, -1e9)
        probs = self._softmax(masked_logits)
        best = int(np.argmax(masked_logits))
        confidence = float(probs[best])
        th = self.threshold if threshold is None else threshold
        accepted = confidence >= th if th > 0 else True
        return best, confidence, accepted

    def _softmax(self, x: np.ndarray) -> np.ndarray:
        x = x - np.max(x)
        exp = np.exp(x)
        return exp / (exp.sum() + 1e-9)

    def action_dict(self, idx: int) -> Dict[str, Any]:
        """离散索引转动作字典（同 JS actionTuple）"""
        if idx == 0:
            return {'moveX': 0, 'moveY': 0, 'attack': 'wait', 'skillSlot': 0}
        if idx == 1:
            return {'moveX': 0, 'moveY': -1, 'attack': 'wait', 'skillSlot': 0}
        if idx == 2:
            return {'moveX': 0, 'moveY': 1, 'attack': 'wait', 'skillSlot': 0}
        if idx == 3:
            return {'moveX': -1, 'moveY': 0, 'attack': 'wait', 'skillSlot': 0}
        if idx == 4:
            return {'moveX': 1, 'moveY': 0, 'attack': 'wait', 'skillSlot': 0}
        if idx == 5:
            return {'moveX': 0, 'moveY': 0, 'attack': 'j', 'skillSlot': 0}
        if idx == 6:
            return {'moveX': 0, 'moveY': 0, 'attack': 'kj', 'skillSlot': 0}
        if 7 <= idx <= 12:
            return {'moveX': 0, 'moveY': 0, 'attack': 'skill', 'skillSlot': idx - 6}
        return {'moveX': 0, 'moveY': 0, 'attack': 'wait', 'skillSlot': 0}

def main():
    import argparse, sys
    from pk_features import features
    from pk_mask import mask, mask_to_array

    parser = argparse.ArgumentParser()
    parser.add_argument('--policy', required=True, help='pk-policy.json 路径')
    parser.add_argument('--obs', help '单条紧凑观测 JSON 字符串')
    parser.add_argument('--replay', help='回放 JSONL 文件，批量推理对比')
    parser.add_argument('--threshold', type=float, help='覆盖置信度阈值')
    args = parser.parse_args()

    policy = BCPolicy(args.policy)

    if args.obs:
        import json as _json
        c = _json.loads(args.obs)
        f = features(c)
        m = mask(c)
        mask_arr = mask_to_array(m)
        idx, conf, acc = policy.predict(np.array(f), mask_arr, args.threshold)
        act = policy.action_dict(idx)
        print(_json.dumps({'action': act, 'index': idx, 'confidence': conf, 'accepted': acc}, separators=(',', ':')))
        return

    if args.replay:
        correct = 0
        total = 0
        with open(args.replay, 'r', encoding='utf-8') as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                row = _json.loads(line)
                c = row.get('o')
                a = row.get('a')
                if not (c and a):
                    continue
                f = features(c)
                m = mask(c)
                mask_arr = mask_to_array(m)
                idx, conf, acc = policy.predict(np.array(f), mask_arr, args.threshold)
                expert_idx = {'wait':0,'up':1,'down':2,'left':3,'right':4,'j':5,'kj':6,
                              'skill1':7,'skill2':8,'skill3':9,'skill4':10,'skill5':11,'skill6':12}.get(a[2], 0)
                if a[2] == 'skill':
                    expert_idx = 6 + int(a[3])
                if idx == expert_idx:
                    correct += 1
                total += 1
        print(f"[pk_bc] 回放评测：{correct}/{total} = {correct/max(1,total)*100:.2f}% 动作一致")
        return

    parser.print_help()

if __name__ == '__main__':
    main()