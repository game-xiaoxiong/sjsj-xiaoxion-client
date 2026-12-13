#!/usr/bin/env python3
"""
校场 PK 训练数据筛选：从回放中抽取优质片段（胜场、战损比高、无空放），
生成监督学习数据集（观测+动作掩码+专家动作）。
输出：NPZ 格式，包含 features, actions, masks, match_keys, timestamps
"""
import json
import os
import random
import argparse
from pathlib import Path
from typing import Dict, List, Tuple, Any, Optional
import numpy as np

from pk_features import features, is_compact, FEATURE_SIZE_V3, FEATURE_VERSION
from pk_mask import mask, allowed, neutral

ACTIONS = ['wait', 'up', 'down', 'left', 'right', 'j', 'kj',
           'skill1', 'skill2', 'skill3', 'skill4', 'skill5', 'skill6']
ACTION_TO_IDX = {a: i for i, a in enumerate(ACTIONS)}

def action_to_idx(action: Dict) -> int:
    """将动作字典映射到离散索引"""
    atk = action.get('attack', 'wait')
    if atk == 'wait':
        mx, my = action.get('moveX', 0), action.get('moveY', 0)
        if mx == 0 and my == 0:
            return 0
        if mx == 0 and my == -1:
            return 1
        if mx == 0 and my == 1:
            return 2
        if mx == -1 and my == 0:
            return 3
        if mx == 1 and my == 0:
            return 4
        return 0
    if atk == 'j':
        return 5
    if atk == 'kj':
        return 6
    if atk == 'skill':
        slot = int(action.get('skillSlot', 0))
        if 1 <= slot <= 6:
            return 6 + slot
    return 0

def idx_to_action(idx: int) -> Dict:
    """离散索引转回动作字典（用于推理导出）"""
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

def mask_to_array(m: Dict) -> np.ndarray:
    """掩码转 13 维布尔数组，顺序对应 ACTIONS"""
    arr = np.zeros(13, dtype=bool)
    arr[0] = True  # wait 永远允许
    arr[1] = m['mv']['up']
    arr[2] = m['mv']['down']
    arr[3] = m['mv']['left']
    arr[4] = m['mv']['right']
    arr[5] = m['j']
    arr[6] = m['kj']
    for slot in range(1, 7):
        arr[6 + slot] = m['sk'].get(slot, False)
    return arr

def compute_quality(row: Dict, meta: Dict) -> float:
    """计算单步质量分：胜场加分、战损比好加分、动作合规加分、无空放加分"""
    score = 0.0
    # 胜场
    if meta.get('outcome') == 'win':
        score += 2.0
    elif meta.get('outcome') == 'loss':
        score -= 0.5
    # 战损比（承伤越少越好）
    dealt = meta.get('stats', {}).get('dealt', 0)
    taken = meta.get('stats', {}).get('taken', 0)
    if dealt > 0:
        ratio = taken / max(1, dealt)
        if ratio < 0.8:
            score += 1.5
        elif ratio < 1.2:
            score += 0.5
        elif ratio > 2.0:
            score -= 1.0
    # 动作合规
    c = row.get('o')
    a = row.get('a')
    if c and a:
        m = mask(c)
        norm = {'moveX': a[0], 'moveY': a[1], 'attack': a[2], 'skillSlot': a[3]}
        if allowed(m, norm):
            score += 0.3
        else:
            score -= 0.5
    # 来源：rule/ai/policy 都可，但 policy 置信度高的更好
    src = row.get('s', '')
    if src == 'policy':
        score += 0.2
    return score

def load_replays(replay_dir: str, since_day: str = '') -> List[Tuple[List[Dict], Dict]]:
    """加载回放目录下所有场次，返回 [(rows, meta), ...]"""
    root = Path(replay_dir)
    if not root.exists():
        return []
    matches = []
    for day_dir in sorted(root.iterdir()):
        if not day_dir.is_dir() or not day_dir.name.isdigit() or len(day_dir.name) != 8:
            continue
        if since_day and day_dir.name < since_day:
            continue
        for jsonl in day_dir.glob('*.jsonl'):
            meta_file = jsonl.with_suffix('.meta.json')
            meta = {}
            if meta_file.exists():
                try:
                    meta = json.loads(meta_file.read_text(encoding='utf-8'))
                except Exception:
                    pass
            rows = []
            try:
                with open(jsonl, 'r', encoding='utf-8') as f:
                    for line in f:
                        line = line.strip()
                        if line:
                            rows.append(json.loads(line))
            except Exception:
                continue
            if rows:
                matches.append((rows, meta))
    return matches

def build_dataset(replay_dir: str, out_path: str, since_day: str = '',
                  min_quality: float = 0.0, max_samples: int = 0,
                  val_split: float = 0.1, seed: int = 42) -> Dict[str, Any]:
    """构建训练数据集"""
    random.seed(seed)
    np.random.seed(seed)

    matches = load_replays(replay_dir, since_day)
    print(f"[pk_dataset] 加载 {len(matches)} 场回放")

    all_features = []
    all_actions = []
    all_masks = []
    all_match_keys = []
    all_timestamps = []
    all_qualities = []

    for rows, meta in matches:
        match_key = meta.get('matchKey', '')
        for row in rows:
            c = row.get('o')
            a = row.get('a')
            if not (c and a and is_compact(c)):
                continue
            # 质量过滤
            q = compute_quality(row, meta)
            if q < min_quality:
                continue
            # 特征
            f = features(c)
            if len(f) != FEATURE_SIZE_V3:
                continue
            # 动作索引
            act_idx = action_to_idx({'moveX': a[0], 'moveY': a[1], 'attack': a[2], 'skillSlot': a[3]})
            # 掩码
            m = mask(c)
            mask_arr = mask_to_array(m)
            # 如果专家动作不在掩码内，跳过（或可改为最近合法动作）
            if not mask_arr[act_idx]:
                continue

            all_features.append(f)
            all_actions.append(act_idx)
            all_masks.append(mask_arr)
            all_match_keys.append(match_key)
            all_timestamps.append(row.get('t', 0))
            all_qualities.append(q)

    if not all_features:
        raise ValueError("无有效训练样本，请降低 min_quality 或检查回放")

    # 按场次分层划分训练/验证集（避免同一场次同时出现在两集）
    unique_keys = list(dict.fromkeys(all_match_keys))  # 保序去重
    random.shuffle(unique_keys)
    val_count = max(1, int(len(unique_keys) * val_split))
    val_keys = set(unique_keys[:val_count])

    train_idx = [i for i, k in enumerate(all_match_keys) if k not in val_keys]
    val_idx = [i for i, k in enumerate(all_match_keys) if k in val_keys]

    def split(arr, idx):
        return [arr[i] for i in idx]

    train_data = {
        'features': np.array(split(all_features, train_idx), dtype=np.float32),
        'actions': np.array(split(all_actions, train_idx), dtype=np.int64),
        'masks': np.array(split(all_masks, train_idx), dtype=bool),
        'match_keys': split(all_match_keys, train_idx),
        'timestamps': split(all_timestamps, train_idx),
        'qualities': split(all_qualities, train_idx)
    }
    val_data = {
        'features': np.array(split(all_features, val_idx), dtype=np.float32),
        'actions': np.array(split(all_actions, val_idx), dtype=np.int64),
        'masks': np.array(split(all_masks, val_idx), dtype=bool),
        'match_keys': split(all_match_keys, val_idx),
        'timestamps': split(all_timestamps, val_idx),
        'qualities': split(all_qualities, val_idx)
    }

    # 限制样本数
    if max_samples and len(train_data['features']) > max_samples:
        perm = np.random.permutation(len(train_data['features']))[:max_samples]
        for k in train_data:
            if isinstance(train_data[k], np.ndarray):
                train_data[k] = train_data[k][perm]
            else:
                train_data[k] = [train_data[k][i] for i in perm]

    print(f"[pk_dataset] 训练集 {len(train_data['features'])} 样本，验证集 {len(val_data['features'])} 样本")
    print(f"  动作分布: {np.bincount(train_data['actions'], minlength=13)}")
    print(f"  掩码可用率: {train_data['masks'].mean(axis=0)}")

    # 保存 NPZ
    np.savez_compressed(out_path,
        train_features=train_data['features'], train_actions=train_data['actions'],
        train_masks=train_data['masks'],
        val_features=val_data['features'], val_actions=val_data['actions'],
        val_masks=val_data['masks'],
        feature_version=FEATURE_VERSION, feature_size=FEATURE_SIZE_V3,
        action_version=1, actions=json.dumps(ACTIONS))
    print(f"[pk_dataset] 已保存 {out_path}")
    return {'train': train_data, 'val': val_data}

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--replay-dir', default='../ElectronHost/data/pk-replay')
    parser.add_argument('--out', default='data/pk_dataset.npz')
    parser.add_argument('--since', default='')
    parser.add_argument('--min-quality', type=float, default=0.0)
    parser.add_argument('--max-samples', type=int, default=0)
    parser.add_argument('--val-split', type=float, default=0.1)
    parser.add_argument('--seed', type=int, default=42)
    args = parser.parse_args()

    os.makedirs(os.path.dirname(args.out) or '.', exist_ok=True)
    build_dataset(args.replay_dir, args.out, args.since, args.min_quality,
                  args.max_samples, args.val_split, args.seed)

if __name__ == '__main__':
    main()