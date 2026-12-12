"""校场 PK 动作掩码（Python 镜像）。

与 ElectronHost/src/pk-mask.js 保持逐位一致：训练（BC/RL）与线上执行使用同一套
可用性判定，避免“训练时能选、线上发不出去”。输入是紧凑观测 v1
（ElectronHost/src/pk-obs.js 的输出）。

用法（一致性校验）：
    python pk_mask.py --check <compact-observations.json>
标准输出为 {"masks": [...]}，与 tools/test-pk-mask.js 的 JS 结果比对。
"""
import json
import sys

Y_TOLERANCE = 12
STEP_X = 24
STEP_Y = 18


def _num(value, fallback=0):
    try:
        number = float(value)
    except (TypeError, ValueError):
        return fallback
    return number if number == number and abs(number) != float('inf') else fallback


def walkable(grid, me_x, me_y, world_x, world_y):
    """未知（越界/无网格）按可走处理，与 Hook 的 gridFree 一致。"""
    if not isinstance(grid, dict):
        return True
    rows = grid.get('r')
    cells = grid.get('c')
    if not isinstance(rows, list) or not isinstance(cells, list) or len(cells) < 2:
        return True
    cw, ch = _num(cells[0]), _num(cells[1])
    if cw <= 0 or ch <= 0:
        return True
    cx = int(_num(me_x) // cw)
    cy = int(_num(me_y) // ch)
    gx = int(_num(world_x) // cw) - cx + 2
    gy = int(_num(world_y) // ch) - cy + 2
    if not (0 <= gy < len(rows)):
        return True
    row = rows[gy]
    if not isinstance(row, str) or not (0 <= gx < len(row)):
        return True
    return row[gx] != '1'


def mask(compact):
    empty = {
        'mv': {'up': False, 'down': False, 'left': False, 'right': False},
        'j': False, 'kj': False,
        'sk': {str(slot): False for slot in range(1, 7)},
    }
    if not isinstance(compact, dict) or not isinstance(compact.get('me'), list) or not isinstance(compact.get('en'), list):
        return empty
    me, en = compact['me'], compact['en']
    if len(me) < 4 or len(en) < 2:
        return empty
    x, y = _num(me[2]), _num(me[3])
    ax, ay = abs(_num(en[0])), abs(_num(en[1]))
    keys = compact.get('k') if isinstance(compact.get('k'), list) else [45, 120]
    j_range = _num(keys[0], 45)
    kj_range = _num(keys[1], 120)
    grid = compact.get('g')
    result = {
        'mv': {
            'up': walkable(grid, x, y, x, y - STEP_Y),
            'down': walkable(grid, x, y, x, y + STEP_Y),
            'left': walkable(grid, x, y, x - STEP_X, y),
            'right': walkable(grid, x, y, x + STEP_X, y),
        },
        'j': ay <= Y_TOLERANCE and ax <= j_range + Y_TOLERANCE,
        'kj': ay <= Y_TOLERANCE and ax <= kj_range,
        'sk': {str(slot): False for slot in range(1, 7)},
    }
    for skill in compact.get('rd') or []:
        if not isinstance(skill, list) or len(skill) < 4:
            continue
        slot = int(_num(skill[0]))
        if slot < 1 or slot > 6:
            continue
        method, reach, ry = int(_num(skill[1])), _num(skill[2]), _num(skill[3])
        if method == 2:
            ok = reach > 0 and ax * ax + ay * ay < reach * reach * 0.7
        elif method == 1:
            ok = ax < reach - 12 and ay < max(12, ry)
        else:
            ok = ax < 100 and ay < 30
        if ok:
            result['sk'][str(slot)] = True
    return result


def allowed(mask_result, action):
    if not isinstance(mask_result, dict) or not isinstance(action, dict):
        return False
    dx, dy = int(_num(action.get('moveX'))), int(_num(action.get('moveY')))
    if dx < -1 or dx > 1 or dy < -1 or dy > 1:
        return False
    mv = mask_result.get('mv') or {}
    if dx < 0 and not mv.get('left'):
        return False
    if dx > 0 and not mv.get('right'):
        return False
    if dy < 0 and not mv.get('up'):
        return False
    if dy > 0 and not mv.get('down'):
        return False
    attack = str(action.get('attack') or 'wait')
    if attack == 'wait':
        return True
    if attack == 'j':
        return bool(mask_result.get('j'))
    if attack == 'kj':
        return bool(mask_result.get('kj'))
    if attack == 'skill':
        slot = int(_num(action.get('skillSlot')))
        return 1 <= slot <= 6 and bool((mask_result.get('sk') or {}).get(str(slot)))
    return False


def main(argv):
    if len(argv) >= 3 and argv[1] == '--check':
        with open(argv[2], 'r', encoding='utf-8') as handle:
            payload = json.load(handle)
        items = payload if isinstance(payload, list) else [payload]
        sys.stdout.write(json.dumps({'masks': [mask(item) for item in items]}, ensure_ascii=False))
        return 0
    sys.stderr.write('usage: python pk_mask.py --check <compact-observations.json>\n')
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
