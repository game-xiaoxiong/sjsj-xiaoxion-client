#!/usr/bin/env python3
"""
校场 PK 特征提取（与 JS src/pk-obs.js features() 逐位一致）。
支持 v1/v2/v3 紧凑观测，输出归一化裁剪到 [-2, 2] 的定长向量。
"""
import json
import math
from typing import Dict, List, Any, Optional

FEATURE_SIZE_V1 = 40
FEATURE_SIZE_V2 = 43
FEATURE_SIZE_V3 = 55
FEATURE_VERSION = 3

CONTROL_KEYWORDS = [
    '眩晕', '晕眩', '定身', '击飞', '浮空', '冰冻', '冻结', '束缚', '禁锢',
    '沉默', '恐惧', '击倒', '倒地', '石化', '麻痹', '减速', '击退', '拉回', '吸附'
]

def num(value: Any, fallback: float = 0) -> float:
    try:
        n = float(value)
        return n if n == n else fallback
    except (TypeError, ValueError):
        return fallback

def clip(v: float, lo: float = -2.0, hi: float = 2.0) -> float:
    return max(lo, min(hi, v))

def is_compact(c: Dict) -> bool:
    return (c and isinstance(c, dict) and c.get('v') in (1, 2, 3)
            and isinstance(c.get('me'), list) and isinstance(c.get('en'), list)
            and isinstance(c.get('rd'), list))

def skill_reach(skill: Dict) -> int:
    method = int(num(skill.get('hitTestMethod', 0)))
    if method == 2:
        return max(0, int(round(num(skill.get('rangeR', 0)))))
    return max(0, int(round(abs(num(skill.get('x', 0))) + num(skill.get('rangeX', 0)))))

def skill_y(skill: Dict) -> int:
    method = int(num(skill.get('hitTestMethod', 0)))
    if method == 1:
        return max(12, int(round(abs(num(skill.get('rangeY', 0))) / 2 - 5)))
    return int(round(abs(num(skill.get('rangeY', 0)))))

def legacy_features(c: Dict, version: int) -> List[float]:
    """v1/v2 共用 43 维特征（v1 缺 ar 时按就绪处理）"""
    out = []
    if not is_compact(c):
        return [0.0] * FEATURE_SIZE_V2

    ax = abs(c['en'][0])
    ay = abs(c['en'][1])

    # 0-3: 血量/蓝量/相对血量差
    out.append(clip(c['me'][0] / 50.0 - 1))
    out.append(clip(c['me'][1] / 50.0 - 1))
    out.append(clip(c['en'][2] / 50.0 - 1))
    out.append(clip(c['me'][0] / 50.0 - 1 - (c['en'][2] / 50.0 - 1)))

    # 4-6: 距离特征
    out.append(clip(min(ax, 600) / 300.0 - 1))
    out.append(clip(min(ay, 150) / 75.0 - 1))
    out.append(clip(min(math.hypot(ax, ay), 600) / 300.0 - 1))

    # 7-9: 硬直/动作状态（我方硬直、敌方技能、敌方硬直）
    out.append(1.0 if c['me'][7] else -1.0)
    out.append(1.0 if c['en'][7] else -1.0)
    out.append(1.0 if c['en'][6] else -1.0)

    # 10-11: 空中状态
    out.append(1.0 if c['me'][6] < 0 else -1.0)
    out.append(1.0 if c['en'][5] < 0 else -1.0)

    # 12-14: 追踪/范围/攻击就绪
    out.append(1.0 if c.get('c', 1) else -1.0)
    out.append(1.0 if min(ax, 400) <= c['k'][0] else -1.0)
    out.append(1.0 if min(ax, 400) <= c['k'][1] else -1.0)
    ar = c.get('ar', 1)
    out.append(-1.0 if ar == 0 else 1.0)

    # 15-32: 6 个技能槽的可用性 + 范围 + Y容差（每槽 3 维）
    by_slot = {int(s[0]): s for s in c['rd'] if isinstance(s, list) and len(s) >= 4}
    for slot in range(1, 7):
        s = by_slot.get(slot)
        out.append(1.0 if s else -1.0)
        out.append(clip(min(s[2], 600) / 300.0 - 1) if s else 0.0)
        out.append(clip(min(s[3], 120) / 60.0 - 1) if s else 0.0)

    # 33-36: 飞行道具特征
    near = c['hz'][0] if c.get('hz') else None
    out.append(1.0 if near else -1.0)
    out.append(clip(1.0 - near[2] / 600.0) if near else 0.0)
    out.append(float(num(near[0]) and (1 if near[0] > 0 else -1)) if near else 0.0)
    out.append(float(num(near[1]) and (1 if near[1] > 0 else -1)) if near else 0.0)

    # 37-41: 局部可走性 5 格（上下左右中）
    rows = c.get('g', {}).get('r', [])
    def cell(gx, gy):
        row = rows[2 + gy] if 0 <= 2 + gy < len(rows) else ''
        return -1.0 if row and row[2 + gx] == '1' else 1.0
    out.append(cell(0, -1))
    out.append(cell(0, 1))
    out.append(cell(-1, 0))
    out.append(cell(1, 0))
    out.append(cell(0, 0))

    # 填充到目标维度
    target = FEATURE_SIZE_V2 if version == 2 else FEATURE_SIZE_V1
    while len(out) < target:
        out.append(0.0)
    return [clip(v) for v in out[:target]]

def features(c: Dict) -> List[float]:
    """v3 特征（55 维），向后兼容 v1/v2"""
    if not c or not isinstance(c, dict):
        return [0.0] * FEATURE_SIZE_V3

    version = c.get('v', 1)
    if version == 1 or version == 2:
        return legacy_features(c, version)

    if not is_compact(c):
        return [0.0] * FEATURE_SIZE_V3

    out = []
    ax = abs(c['en'][0])
    ay = abs(c['en'][1])

    # 0-6: 基础血量/蓝量/距离（7 维）
    out.append(clip(c['me'][0] / 50.0 - 1))
    out.append(clip(c['me'][1] / 50.0 - 1))
    out.append(clip(c['en'][2] / 50.0 - 1))
    out.append(clip(c['me'][0] / 50.0 - 1 - (c['en'][2] / 50.0 - 1)))
    out.append(clip(min(ax, 600) / 300.0 - 1))
    out.append(clip(min(ay, 150) / 75.0 - 1))
    out.append(clip(min(math.hypot(ax, ay), 600) / 300.0 - 1))

    # 7-12: 技能倍率（6 槽，归一化到 [-2,2]，100%→-1, 600%→1）
    by_slot = {int(s[0]): s for s in c['rd'] if isinstance(s, list) and len(s) >= 4}
    for slot in range(1, 7):
        s = by_slot.get(slot)
        mult = s[4] if s and len(s) > 4 else 100
        out.append(clip(min(mult, 600) / 300.0 - 1))

    # 13-18: 技能控制属性（6 槽，0/1 → -1/1）
    for slot in range(1, 7):
        s = by_slot.get(slot)
        ctrl = s[5] if s and len(s) > 5 else 0
        out.append(1.0 if ctrl else -1.0)

    # 19-20: J/KJ 冷却就绪
    j_ready = 1.0 if (len(c['me']) > 8 and c['me'][8] <= 0) else -1.0
    kj_ready = 1.0 if (len(c['me']) > 9 and c['me'][9] <= 0) else -1.0
    out.append(j_ready)
    out.append(kj_ready)

    # 21-22: 敌人当前技能倍率和控制
    enemy_mult = clip(min(c['en'][10], 600) / 300.0 - 1) if len(c['en']) > 10 else 0.0
    enemy_ctrl = 1.0 if (len(c['en']) > 11 and c['en'][11]) else -1.0
    out.append(enemy_mult)
    out.append(enemy_ctrl)

    # 23-26: 硬直/动作状态
    out.append(1.0 if c['me'][7] else -1.0)
    out.append(1.0 if c['en'][7] else -1.0)
    out.append(1.0 if c['en'][6] else -1.0)
    out.append(1.0 if c['me'][6] < 0 else -1.0)

    # 27-30: 追踪/范围/攻击就绪
    out.append(1.0 if c.get('c', 1) else -1.0)
    out.append(1.0 if min(ax, 400) <= c['k'][0] else -1.0)
    out.append(1.0 if min(ax, 400) <= c['k'][1] else -1.0)
    out.append(-1.0 if c.get('ar', 1) == 0 else 1.0)

    # 31-48: 技能可用性/范围/Y容差（6 槽 × 3）
    for slot in range(1, 7):
        s = by_slot.get(slot)
        out.append(1.0 if s else -1.0)
        out.append(clip(min(s[2], 600) / 300.0 - 1) if s else 0.0)
        out.append(clip(min(s[3], 120) / 60.0 - 1) if s else 0.0)

    # 49-52: 飞行道具
    near = c['hz'][0] if c.get('hz') else None
    out.append(1.0 if near else -1.0)
    out.append(clip(1.0 - near[2] / 600.0) if near else 0.0)
    out.append(float(num(near[0]) and (1 if near[0] > 0 else -1)) if near else 0.0)
    out.append(float(num(near[1]) and (1 if near[1] > 0 else -1)) if near else 0.0)

    # 53-57: 局部可走性 5 格
    rows = c.get('g', {}).get('r', [])
    def cell(gx, gy):
        row = rows[2 + gy] if 0 <= 2 + gy < len(rows) else ''
        return -1.0 if row and row[2 + gx] == '1' else 1.0
    out.append(cell(0, -1))
    out.append(cell(0, 1))
    out.append(cell(-1, 0))
    out.append(cell(1, 0))
    out.append(cell(0, 0))

    # 填充到 55 维
    while len(out) < FEATURE_SIZE_V3:
        out.append(0.0)

    return [clip(v) for v in out[:FEATURE_SIZE_V3]]

def load_skill_info_cache(kb_path: str) -> Dict[str, Dict]:
    """从知识库加载技能倍率与控制标记，供观测构造时回查"""
    cache = {}
    try:
        with open(kb_path, 'r', encoding='utf-8') as f:
            data = json.load(f)
        for record in data.get('records', []):
            if record.get('kind') != 'soul':
                continue
            lines = str(record.get('text', '')).split('\n')
            def desc_for(name: str) -> str:
                key = name.strip()
                if not key:
                    return ''
                for line in lines:
                    if f'] {key}' in line:
                        return line
                return ''
            for skill in record.get('skills', []):
                name = str(skill.get('name', '')).strip()
                if not name:
                    continue
                text = str(skill.get('maxLevelText', '')) + ' ' + desc_for(name)
                multiplier = 100
                import re
                m = re.search(r'攻击倍率(\d+)%', text)
                if m:
                    multiplier = max(100, min(600, int(m.group(1))))
                has_control = any(kw in text for kw in CONTROL_KEYWORDS)
                if name not in cache:
                    cache[name] = {'multiplier': multiplier, 'has_control': has_control}
    except Exception:
        pass
    return cache

def main():
    import argparse, sys
    parser = argparse.ArgumentParser()
    parser.add_argument('--check', help='JSONL 回放文件，逐行输出特征向量')
    parser.add_argument('--single', help='单条紧凑观测 JSON')
    parser.add_argument('--kb', help='知识库路径（用于技能信息回查）')
    args = parser.parse_args()

    if args.single:
        c = json.loads(args.single)
        f = features(c)
        print(json.dumps(f, separators=(',', ':')))
        return

    if args.check:
        skill_cache = load_skill_info_cache(args.kb) if args.kb else {}
        with open(args.check, 'r', encoding='utf-8') as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                row = json.loads(line)
                c = row.get('o')
                if c:
                    f = features(c)
                    print(json.dumps(f, separators=(',', ':')))
        return

    parser.print_help()

if __name__ == '__main__':
    main()