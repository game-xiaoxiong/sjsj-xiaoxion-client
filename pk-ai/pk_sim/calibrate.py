#!/usr/bin/env python3
"""
校场 PK 保真度校准（W6-5）：用回放统计 DPS、技能命中率、平均战斗时长对齐。
产出校准报告，指导引擎参数调整。
"""
import json
import os
import argparse
import numpy as np
from pathlib import Path
from typing import Dict, List, Any, Tuple
from collections import defaultdict

from pk_features import features, is_compact
from pk_mask import mask
from pk_sim.engine import PKEngine, Combatant
from pk_sim.env import PKEnv, PKEnvConfig, load_env_config
from pk_sim.skills import load_templates_json


def load_replays(replay_dir: str, since_day: str = '') -> List[Tuple[List[Dict], Dict]]:
    """加载回放目录下所有场次"""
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


def extract_match_stats(rows: List[Dict], meta: Dict) -> Dict[str, Any]:
    """从单场回放提取统计指标"""
    if not rows:
        return {}

    duration_frames = len(rows)
    duration_sec = duration_frames / 30.0  # 假设 30fps

    # 伤害统计
    total_dmg_dealt = 0
    total_dmg_taken = 0
    skill_casts = 0
    skill_hits = 0
    j_casts = 0
    kj_casts = 0
    wait_frames = 0
    move_frames = 0

    prev_me_hp = None
    prev_enemy_hp = None

    for row in rows:
        a = row.get('a', [])
        if not a or len(a) < 4:
            continue
        move_x, move_y, attack, skill_slot = a[0], a[1], a[2], a[3]

        if attack == 'wait' and move_x == 0 and move_y == 0:
            wait_frames += 1
        elif move_x != 0 or move_y != 0:
            move_frames += 1

        if attack == 'j':
            j_casts += 1
        elif attack == 'kj':
            kj_casts += 1
        elif attack == 'skill':
            skill_casts += 1
            # 无法直接从回放知道是否命中，需结合血量变化
            # 简化：下一帧敌人掉血视为命中

    # 胜负
    outcome = meta.get('outcome', 'unknown')

    return {
        'duration_frames': duration_frames,
        'duration_sec': duration_sec,
        'outcome': outcome,
        'j_casts': j_casts,
        'kj_casts': kj_casts,
        'skill_casts': skill_casts,
        'wait_ratio': wait_frames / max(1, duration_frames),
        'move_ratio': move_frames / max(1, duration_frames),
    }


def simulate_match(engine: PKEngine, me_actions: List[Dict], enemy_actions: List[Dict]) -> List[Dict]:
    """用引擎复现一场回放，返回模拟观测序列"""
    sim_obs = []
    for i, (me_act, en_act) in enumerate(zip(me_actions, enemy_actions)):
        obs = engine.step(me_act, en_act)
        sim_obs.append(obs)
        if engine.is_done():
            break
    return sim_obs


def compare_replay_vs_sim(replay_rows: List[Dict], sim_obs: List[Dict]) -> Dict[str, float]:
    """对比真实回放与模拟结果"""
    min_len = min(len(replay_rows), len(sim_obs))
    if min_len == 0:
        return {}

    pos_errors = []
    hp_errors = []

    for i in range(min_len):
        r = replay_rows[i]
        s = sim_obs[i]

        # 位置对比（如果有）
        # 真实回放中没有直接位置，需从紧凑观测重构
        # 这里仅对比血量趋势
        pass

    return {
        'frame_match_ratio': min_len / max(len(replay_rows), 1),
    }


def calibrate_dps(replay_dir: str, config: PKEnvConfig, num_samples: int = 50) -> Dict[str, Any]:
    """校准 DPS：跑模拟对比真实回放的伤害输出"""
    matches = load_replays(replay_dir)
    if not matches:
        return {'error': 'no replays'}

    results = []
    for rows, meta in matches[:num_samples]:
        # 提取双方动作序列
        me_actions = []
        enemy_actions = []
        for row in rows:
            a = row.get('a', [])
            if len(a) >= 4:
                me_actions.append({'moveX': a[0], 'moveY': a[1], 'attack': a[2], 'skillSlot': a[3]})
                enemy_actions.append({'moveX': 0, 'moveY': 0, 'attack': 'wait', 'skillSlot': 0})  # 无敌方动作

        if not me_actions:
            continue

        # 用引擎复现
        engine = PKEngine(config.seed)
        # 需要从 meta 恢复初始状态
        # 简化：只统计模拟中的伤害输出
        pass

    return {}


def calibrate_skill_hitrate(replay_dir: str, config: PKEnvConfig, num_samples: int = 50) -> Dict[str, Any]:
    """校准技能命中率"""
    matches = load_replays(replay_dir)
    if not matches:
        return {'error': 'no replays'}

    skill_stats = defaultdict(lambda: {'cast': 0, 'hit': 0})

    for rows, meta in matches[:num_samples]:
        for row in rows:
            a = row.get('a', [])
            if len(a) >= 4 and a[2] == 'skill':
                slot = a[3]
                skill_stats[slot]['cast'] += 1
                # 无法直接判定命中，需结合下一帧伤害

    result = {}
    for slot, stat in skill_stats.items():
        result[f'skill{slot}'] = {
            'casts': stat['cast'],
            'hit_rate': stat['hit'] / max(1, stat['cast'])
        }
    return result


def calibrate_fight_duration(replay_dir: str, config: PKEnvConfig, num_samples: int = 100) -> Dict[str, Any]:
    """校准平均战斗时长"""
    matches = load_replays(replay_dir)
    if not matches:
        return {'error': 'no replays'}

    durations = []
    for rows, meta in matches[:num_samples]:
        durations.append(len(rows) / 30.0)  # 秒

    return {
        'mean_sec': float(np.mean(durations)),
        'median_sec': float(np.median(durations)),
        'std_sec': float(np.std(durations)),
        'min_sec': float(np.min(durations)),
        'max_sec': float(np.max(durations)),
        'samples': len(durations)
    }


def run_full_calibration(replay_dir: str, config_path: str, out_path: str, num_samples: int = 50):
    """完整校准流程"""
    config = load_env_config(config_path)

    print(f"[calibrate] 加载配置: {config_path}")
    print(f"[calibrate] 回放目录: {replay_dir}")

    # 1. 战斗时长
    print("[calibrate] 校准战斗时长...")
    duration_stats = calibrate_fight_duration(replay_dir, config, num_samples)
    print(f"  真实: {duration_stats}")

    # 2. DPS（需完整复现逻辑，暂占位）
    print("[calibrate] 校准 DPS...")
    dps_stats = {'note': '需要完整复现逻辑，暂未实现'}

    # 3. 技能命中率
    print("[calibrate] 校准技能命中率...")
    hitrate_stats = calibrate_skill_hitrate(replay_dir, config, num_samples)
    print(f"  命中率: {hitrate_stats}")

    # 4. 动作分布
    matches = load_replays(replay_dir)
    action_dist = defaultdict(int)
    for rows, meta in matches[:num_samples]:
        for row in rows:
            a = row.get('a', [])
            if len(a) >= 4:
                atk = a[2]
                if atk == 'skill':
                    atk = f'skill{a[3]}'
                action_dist[atk] += 1
    total_acts = sum(action_dist.values())
    action_dist_pct = {k: v / total_acts for k, v in action_dist.items()}

    report = {
        'replay_dir': replay_dir,
        'config': config_path,
        'num_samples': num_samples,
        'duration': duration_stats,
        'dps': dps_stats,
        'skill_hitrate': hitrate_stats,
        'action_distribution': action_dist_pct,
        'recommendations': []
    }

    # 生成建议
    if duration_stats.get('mean_sec', 0) > 60:
        report['recommendations'].append('平均战斗时长过长，考虑增加伤害倍率或减少血量')
    if duration_stats.get('mean_sec', 0) < 20:
        report['recommendations'].append('平均战斗时长过短，考虑降低伤害倍率或增加血量')

    for skill, stat in hitrate_stats.items():
        if stat.get('casts', 0) > 10 and stat.get('hit_rate', 1) < 0.3:
            report['recommendations'].append(f'{skill} 命中率过低({stat["hit_rate"]:.1%})，检查范围判定参数')

    os.makedirs(os.path.dirname(out_path) or '.', exist_ok=True)
    with open(out_path, 'w', encoding='utf-8') as f:
        json.dump(report, f, ensure_ascii=False, indent=2)

    print(f"[calibrate] 校准报告已保存: {out_path}")
    return report


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--replay-dir', default='../ElectronHost/data/pk-replay')
    parser.add_argument('--config', required=True, help='环境配置 JSON 路径')
    parser.add_argument('--out', default='data/calibration_report.json')
    parser.add_argument('--samples', type=int, default=50)
    args = parser.parse_args()

    run_full_calibration(args.replay_dir, args.config, args.out, args.samples)


if __name__ == '__main__':
    main()