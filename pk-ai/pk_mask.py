#!/usr/bin/env python3
"""
校场 PK 动作掩码 Python 镜像（与 JS src/pk-mask.js 逐位一致）。
用法：
  python pk_mask.py --check compact.json   # 批量校验，输出 JS 端相同结构的掩码数组
  python pk_mask.py --single '{"v":3,...}' # 单条观测输出掩码
"""
import sys
import json
import argparse
from typing import Dict, List, Any, Optional

Y_TOLERANCE = 12
STEP_X = 24
STEP_Y = 18

def num(value: Any, fallback: float = 0) -> float:
    try:
        n = float(value)
        return n if n == n else fallback  # NaN check
    except (TypeError, ValueError):
        return fallback

def walkable(grid: Dict, me_x: float, me_y: float, world_x: float, world_y: float) -> bool:
    if not grid or not isinstance(grid.get('r'), list) or not isinstance(grid.get('c'), list):
        return True
    cw = num(grid['c'][0], 0)
    ch = num(grid['c'][1], 0)
    if cw <= 0 or ch <= 0:
        return True
    cx = int(num(me_x, 0) // cw)
    cy = int(num(me_y, 0) // ch)
    gx = int(num(world_x, 0) // cw) - cx + 2
    gy = int(num(world_y, 0) // ch) - cy + 2
    row = grid['r'][gy] if 0 <= gy < len(grid['r']) else ''
    if not isinstance(row, str) or gx < 0 or gx >= len(row):
        return True
    return row[gx] != '1'

def mask(c: Dict) -> Dict:
    empty = {
        'mv': {'up': False, 'down': False, 'left': False, 'right': False},
        'j': False, 'kj': False,
        'sk': {1: False, 2: False, 3: False, 4: False, 5: False, 6: False}
    }
    if not c or not isinstance(c.get('me'), list) or not isinstance(c.get('en'), list):
        return empty
    x = num(c['me'][2], 0)
    y = num(c['me'][3], 0)
    ax = abs(num(c['en'][0], 0))
    ay = abs(num(c['en'][1], 0))
    j_range = num(c.get('k', [45, 120])[0], 45)
    kj_range = num(c.get('k', [45, 120])[1], 120)
    grid = c.get('g')
    result = {
        'mv': {
            'up': walkable(grid, x, y, x, y - STEP_Y),
            'down': walkable(grid, x, y, x, y + STEP_Y),
            'left': walkable(grid, x, y, x - STEP_X, y),
            'right': walkable(grid, x, y, x + STEP_X, y)
        },
        'j': False, 'kj': False,
        'sk': {1: False, 2: False, 3: False, 4: False, 5: False, 6: False}
    }
    aligned = ay <= Y_TOLERANCE
    result['j'] = aligned and ax <= j_range + Y_TOLERANCE
    result['kj'] = aligned and ax <= kj_range
    for s in c.get('rd', []):
        if not isinstance(s, list) or len(s) < 4:
            continue
        slot = int(num(s[0], 0))
        if not (1 <= slot <= 6):
            continue
        method = int(num(s[1], 0))
        reach = num(s[2], 0)
        ry = num(s[3], 0)
        ok = False
        if method == 2:
            ok = reach > 0 and (ax * ax + ay * ay) < (reach * reach * 0.7)
        elif method == 1:
            ok = ax < reach - 12 and ay < max(12, ry)
        else:
            ok = ax < 100 and ay < 30
        if ok:
            result['sk'][slot] = True
    return result

def allowed(m: Dict, action: Dict) -> bool:
    if not m or not action:
        return False
    dx = int(num(action.get('moveX', 0)))
    dy = int(num(action.get('moveY', 0)))
    if dx < -1 or dx > 1 or dy < -1 or dy > 1:
        return False
    if dx < 0 and not m['mv']['left']:
        return False
    if dx > 0 and not m['mv']['right']:
        return False
    if dy < 0 and not m['mv']['up']:
        return False
    if dy > 0 and not m['mv']['down']:
        return False
    attack = str(action.get('attack', 'wait'))
    if attack == 'wait':
        return True
    if attack == 'j':
        return m['j']
    if attack == 'kj':
        return m['kj']
    if attack == 'skill':
        slot = int(num(action.get('skillSlot', 0)))
        return 1 <= slot <= 6 and m['sk'].get(slot, False)
    return False

def reject_reason(m: Dict, action: Dict) -> str:
    if allowed(m, action):
        return ''
    if not m or not action:
        return 'no-action'
    dx = int(num(action.get('moveX', 0)))
    dy = int(num(action.get('moveY', 0)))
    if dx < 0 and not m['mv']['left']:
        return 'wall-left'
    if dx > 0 and not m['mv']['right']:
        return 'wall-right'
    if dy < 0 and not m['mv']['up']:
        return 'wall-up'
    if dy > 0 and not m['mv']['down']:
        return 'wall-down'
    attack = str(action.get('attack', 'wait'))
    if attack == 'j':
        return 'j-out-of-range'
    if attack == 'kj':
        return 'kj-out-of-range'
    if attack == 'skill':
        return f"skill-{int(num(action.get('skillSlot', 0)))}-unavailable"
    return f"attack-{attack}"

def neutral() -> Dict:
    return {'moveX': 0, 'moveY': 0, 'attack': 'wait', 'skillSlot': 0}


def mask_to_array(m: Dict):
    """掩码转 13 维布尔数组，顺序对应 ACTIONS: wait, up, down, left, right, j, kj, skill1-6"""
    import numpy as np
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


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--check', help='JSONL 文件路径，逐行校验并输出掩码数组')
    parser.add_argument('--single', help='单条紧凑观测 JSON 字符串')
    parser.add_argument('--out', help='输出文件（--check 时用）')
    args = parser.parse_args()

    if args.single:
        c = json.loads(args.single)
        m = mask(c)
        print(json.dumps(m, separators=(',', ':')))
        return

    if args.check:
        masks = []
        with open(args.check, 'r', encoding='utf-8') as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                row = json.loads(line)
                c = row.get('o')
                if c:
                    masks.append(mask(c))
        out = json.dumps({'masks': masks}, separators=(',', ':'))
        if args.out:
            with open(args.out, 'w', encoding='utf-8') as f:
                f.write(out)
        else:
            print(out)
        return

    parser.print_help()

if __name__ == '__main__':
    main()