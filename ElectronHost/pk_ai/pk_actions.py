"""13 个宏动作：wait / 四向移动 / J / KJ / 技能 1~6。

动作是特征与策略之间的最小公共单位：JS（src/pk-policy.js）与 Python
（pk_sim / pk_bc / pk_ppo）必须使用同一顺序，改动需同步两侧并升版本。
"""
from . import pk_mask

ACTIONS = ['wait', 'up', 'down', 'left', 'right', 'j', 'kj',
           'skill1', 'skill2', 'skill3', 'skill4', 'skill5', 'skill6']
ACTION_VERSION = 1


def action_tuple(index):
    name = ACTIONS[index] if 0 <= index < len(ACTIONS) else 'wait'
    if name == 'up':
        return {'moveX': 0, 'moveY': -1, 'attack': 'wait', 'skillSlot': 0}
    if name == 'down':
        return {'moveX': 0, 'moveY': 1, 'attack': 'wait', 'skillSlot': 0}
    if name == 'left':
        return {'moveX': -1, 'moveY': 0, 'attack': 'wait', 'skillSlot': 0}
    if name == 'right':
        return {'moveX': 1, 'moveY': 0, 'attack': 'wait', 'skillSlot': 0}
    if name == 'j':
        return {'moveX': 0, 'moveY': 0, 'attack': 'j', 'skillSlot': 0}
    if name == 'kj':
        return {'moveX': 0, 'moveY': 0, 'attack': 'kj', 'skillSlot': 0}
    if name.startswith('skill'):
        return {'moveX': 0, 'moveY': 0, 'attack': 'skill', 'skillSlot': int(name[5:])}
    return {'moveX': 0, 'moveY': 0, 'attack': 'wait', 'skillSlot': 0}


def index_of(move_x, move_y, attack, skill_slot):
    attack = str(attack or 'wait')
    if attack == 'skill':
        slot = int(skill_slot or 0)
        return 6 + slot if 1 <= slot <= 6 else 0
    if attack in ('j', 'kj'):
        return 5 if attack == 'j' else 6
    if move_x < 0:
        return 3
    if move_x > 0:
        return 4
    if move_y < 0:
        return 1
    if move_y > 0:
        return 2
    return 0


def mask_allowed(compact):
    """把动作掩码展开成长度 13 的可用性数组。"""
    result = pk_mask.mask(compact)
    allowed = [False] * len(ACTIONS)
    allowed[0] = True
    allowed[1] = bool(result['mv'].get('up'))
    allowed[2] = bool(result['mv'].get('down'))
    allowed[3] = bool(result['mv'].get('left'))
    allowed[4] = bool(result['mv'].get('right'))
    allowed[5] = bool(result.get('j'))
    allowed[6] = bool(result.get('kj'))
    for slot in range(1, 7):
        allowed[6 + slot] = bool((result.get('sk') or {}).get(str(slot)))
    return allowed


def mask_argmax(logits, allowed):
    """在掩码允许的动作里取最大；全部不可用时返回 0（wait）。"""
    best, best_value = 0, None
    for index, ok in enumerate(allowed):
        if not ok:
            continue
        value = float(logits[index])
        if best_value is None or value > best_value:
            best, best_value = index, value
    return best


def softmax(logits):
    import math
    values = [float(v) for v in logits]
    peak = max(values) if values else 0.0
    exps = [math.exp(v - peak) for v in values]
    total = sum(exps) or 1.0
    return [v / total for v in exps]
