"""紧凑观测特征（与 ElectronHost/src/pk-obs.js features() 逐位一致）。

v3（55 维）：增加技能倍率、控制属性、独立 J/KJ 冷却、敌人技能信息。
v1/v2（43 维）：保持旧行为，确保历史回放/模型可用。
"""
import math

FEATURE_VERSION = 3
FEATURE_SIZE = 43
V3_FEATURE_SIZE = 55


def _num(value, fallback=0.0):
    try:
        number = float(value)
    except (TypeError, ValueError):
        return fallback
    return number if math.isfinite(number) else fallback


def _sign(value):
    return 1.0 if value > 0 else (-1.0 if value < 0 else 0.0)


def features(compact):
    if not isinstance(compact, dict) or not isinstance(compact.get('me'), list) or not isinstance(compact.get('en'), list):
        version = _num(compact.get('v'), 1) if isinstance(compact, dict) else 1
        return [0.0] * (V3_FEATURE_SIZE if version >= 3 else FEATURE_SIZE)
    version = _num(compact.get('v'), 1)
    if version >= 3:
        return _features_v3(compact)
    return _features_legacy(compact)


def _features_legacy(compact):
    me, en = compact['me'], compact['en']
    ax, ay = abs(_num(en[0])), abs(_num(en[1]))
    out = []
    hp = _num(me[0]) / 50.0 - 1.0
    mp = _num(me[1]) / 50.0 - 1.0
    ehp = _num(en[2]) / 50.0 - 1.0
    out.extend([hp, mp, ehp])
    out.append(hp - ehp)
    out.extend([min(ax, 600) / 300 - 1, min(ay, 150) / 75 - 1,
                min(math.hypot(ax, ay), 600) / 300 - 1])
    src = compact.get('src') or {}
    # 与 JS 相同：第 3 个分量取 en[6]（硬直），不是技能 ID。
    out.extend([1 if me[7] else -1, 1 if en[7] else -1, 1 if en[6] else -1])
    out.extend([1 if _num(me[6]) < 0 else -1, 1 if _num(en[5]) < 0 else -1])
    keys = compact.get('k') if isinstance(compact.get('k'), list) else [45, 120]
    j_range, kj_range = _num(keys[0], 45), _num(keys[1], 120)
    out.extend([1 if compact.get('c') else -1,
                1 if min(ax, 400) <= j_range else -1,
                1 if min(ax, 400) <= kj_range else -1,
                -1 if compact.get('ar') == 0 else 1])
    ready = {}
    for skill in compact.get('rd') or []:
        if isinstance(skill, list) and len(skill) >= 4:
            ready[int(_num(skill[0]))] = skill
    for slot in range(1, 7):
        skill = ready.get(slot)
        out.append(1 if skill else -1)
        out.append(min(_num(skill[2]), 600) / 300 - 1 if skill else 0.0)
        out.append(min(_num(skill[3]), 120) / 60 - 1 if skill else 0.0)
    hazards = compact.get('hz') or []
    near = hazards[0] if hazards and isinstance(hazards[0], list) and len(hazards[0]) >= 4 else None
    out.append(1 if near else -1)
    out.append(max(-2.0, min(2.0, 1 - _num(near[2]) / 600)) if near else 0.0)
    out.append(_sign(_num(near[0])) if near else 0.0)
    out.append(_sign(_num(near[1])) if near else 0.0)
    grid = compact.get('g') if isinstance(compact.get('g'), dict) else {}
    rows = grid.get('r') if isinstance(grid.get('r'), list) else []

    def cell(gx, gy):
        try:
            row = rows[2 + gy]
            return -1.0 if row[2 + gx] == '1' else 1.0
        except (IndexError, TypeError):
            return 1.0

    out.extend([cell(0, -1), cell(0, 1), cell(-1, 0), cell(1, 0), cell(0, 0)])
    while len(out) < FEATURE_SIZE:
        out.append(0.0)
    return [max(-2.0, min(2.0, float(v))) for v in out]

def _features_v3(compact):
    """55 维特征，与 JS pk-obs.js features() 的 v3 分支逐位一致。"""
    me, en = compact['me'], compact['en']
    ax, ay = abs(_num(en[0])), abs(_num(en[1]))
    out = []
    # 0-6 基础
    hp = _num(me[0]) / 50.0 - 1.0
    mp = _num(me[1]) / 50.0 - 1.0
    ehp = _num(en[2]) / 50.0 - 1.0
    out.extend([hp, mp, ehp, hp - ehp])
    out.extend([min(ax, 600) / 300 - 1, min(ay, 150) / 75 - 1,
                min(math.hypot(ax, ay), 600) / 300 - 1])
    # 7-12 技能倍率（6 槽）
    ready = {}
    for skill in compact.get('rd') or []:
        if isinstance(skill, list) and len(skill) >= 1:
            try:
                ready[int(_num(skill[0]))] = skill
            except (TypeError, ValueError):
                pass
    for slot in range(1, 7):
        skill = ready.get(slot)
        multiplier = _num(skill[4], 100) if skill and len(skill) > 4 else 100
        out.append(min(multiplier, 600) / 300 - 1)
    # 13-18 技能控制（6 槽）
    for slot in range(1, 7):
        skill = ready.get(slot)
        control = _num(skill[5], 0) if skill and len(skill) > 5 else 0
        out.append(1.0 if control else -1.0)
    # 19-20 J/KJ 冷却就绪
    j_cooldown = _num(me[8], 0) if len(me) > 8 else 0
    kj_cooldown = _num(me[9], 0) if len(me) > 9 else 0
    out.append(1.0 if j_cooldown <= 0 else -1.0)
    out.append(1.0 if kj_cooldown <= 0 else -1.0)
    # 21-22 敌人技能倍率/控制
    enemy_multiplier = min(_num(en[10], 0), 600) / 300 - 1 if len(en) > 10 else 0.0
    enemy_control = (1.0 if _num(en[11], 0) else -1.0) if len(en) > 11 else -1.0
    out.extend([enemy_multiplier, enemy_control])
    # 23-26 硬直/动作
    out.extend([1 if me[7] else -1, 1 if en[7] else -1, 1 if en[6] else -1])
    out.append(1 if _num(me[6]) < 0 else -1)
    # 27-30 追踪/范围/攻击就绪
    keys = compact.get('k') if isinstance(compact.get('k'), list) else [45, 120]
    j_range = _num(keys[0], 45) if len(keys) > 0 else 45
    kj_range = _num(keys[1], 120) if len(keys) > 1 else 120
    out.extend([1 if compact.get('c') else -1,
                1 if min(ax, 400) <= j_range else -1,
                1 if min(ax, 400) <= kj_range else -1,
                -1 if _num(compact.get('ar'), 1) == 0 else 1])
    # 31-48 技能可用性/范围/Y容差
    for slot in range(1, 7):
        skill = ready.get(slot)
        out.append(1 if skill else -1)
        out.append(min(_num(skill[2]), 600) / 300 - 1 if skill and len(skill) > 2 else 0.0)
        out.append(min(_num(skill[3]), 120) / 60 - 1 if skill and len(skill) > 3 else 0.0)
    # 49-52 飞行道具
    hazards = compact.get('hz') or []
    near = hazards[0] if hazards and isinstance(hazards[0], list) and len(hazards[0]) >= 4 else None
    out.append(1 if near else -1)
    out.append(max(-2.0, min(2.0, 1 - _num(near[2]) / 600)) if near else 0.0)
    out.append(_sign(_num(near[0])) if near else 0.0)
    out.append(_sign(_num(near[1])) if near else 0.0)
    # 53-57 网格
    grid = compact.get('g') if isinstance(compact.get('g'), dict) else {}
    rows = grid.get('r') if isinstance(grid.get('r'), list) else []

    def cell(gx, gy):
        try:
            row = rows[2 + gy]
            return -1.0 if row[2 + gx] == '1' else 1.0
        except (IndexError, TypeError):
            return 1.0

    out.extend([cell(0, -1), cell(0, 1), cell(-1, 0), cell(1, 0), cell(0, 0)])
    while len(out) < V3_FEATURE_SIZE:
        out.append(0.0)
    return [max(-2.0, min(2.0, float(v))) for v in out[:V3_FEATURE_SIZE]]



def features_from_compact_file(compact):
    return features(compact)


def main(argv=None):
    import json
    import sys
    argv = argv if argv is not None else sys.argv[1:]
    if '--check' in argv:
        path = argv[argv.index('--check') + 1]
        with open(path, 'r', encoding='utf-8') as handle:
            payload = json.load(handle)
        items = payload if isinstance(payload, list) else [payload]
        sys.stdout.write(json.dumps({'features': [features(item) for item in items]}, ensure_ascii=False))
        return 0
    sys.stderr.write('usage: python -m pk_ai.pk_features --check <compact-observations.json>\n')
    return 2


if __name__ == '__main__':
    import sys
    sys.exit(main())
