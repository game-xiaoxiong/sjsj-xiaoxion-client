#!/usr/bin/env python3
"""
校场 PK 命中与弹道（W6-2）：范围判定、飞行道具、打断、浮空、连段。
与 engine.py 配合，提供确定性的碰撞检测。
"""
import math
from dataclasses import dataclass
from typing import Dict, List, Optional, Any, Tuple
from enum import IntEnum

from .engine import SkillTemplate, Combatant, Projectile, FaceDir, ActionState


class HitTestMethod(IntEnum):
    DEFAULT = 0
    LINEAR = 1      # 线性/扇形：x 范围 + y 容差
    CIRCULAR = 2    # 圆形/自心：半径判定
    RECT = 3        # 矩形：绝对范围
    SECTOR = 4      # 扇形：角度 + 半径


@dataclass
class HitResult:
    hit: bool
    damage: float = 0
    control_type: str = ""
    control_frames: int = 0
    knockback: float = 0
    launch_height: float = 0


def test_hit(attacker: Combatant, target: Combatant, skill: SkillTemplate) -> HitResult:
    """
    统一命中判定入口：根据 hit_test_method 分发。
    返回 HitResult，供 engine 调用应用伤害/控制。
    """
    dx = abs(target.x - attacker.x)
    dy = abs(target.y - attacker.y)
    face = 1 if attacker.face == FaceDir.RIGHT else -1

    if skill.hit_test_method == HitTestMethod.CIRCULAR:
        return _test_circular(dx, dy, skill)
    elif skill.hit_test_method == HitTestMethod.LINEAR:
        return _test_linear(dx, dy, skill, face)
    elif skill.hit_test_method == HitTestMethod.RECT:
        return _test_rect(dx, dy, skill)
    elif skill.hit_test_method == HitTestMethod.SECTOR:
        return _test_sector(dx, dy, skill, face, attacker.x, attacker.y, target.x, target.y)
    else:
        return _test_default(dx, dy, skill)


def _test_circular(dx: float, dy: float, skill: SkillTemplate) -> HitResult:
    """圆形/自心判定：距离 < radius * sqrt(0.7)"""
    r = skill.range_r
    if r <= 0:
        return HitResult(False)
    hit = dx * dx + dy * dy < (r * r * 0.7)
    if hit:
        return HitResult(True, _base_damage(skill), _control_type(skill), _control_frames(skill),
                         _knockback(skill), _launch_height(skill))
    return HitResult(False)


def _test_linear(dx: float, dy: float, skill: SkillTemplate, face: int) -> HitResult:
    """线性/扇形：前方范围 x ± offset, y 容差"""
    rx = abs(skill.x + skill.range_x) - 12
    ry = max(12, abs(skill.range_y) / 2 - 5)
    # 朝向修正：skill.x 为相对朝向偏移
    rel_x = (target_x := attacker.x + skill.x * face)  # 概念上
    hit = dx < rx and dy < ry
    if hit:
        return HitResult(True, _base_damage(skill), _control_type(skill), _control_frames(skill),
                         _knockback(skill), _launch_height(skill))
    return HitResult(False)


def _test_rect(dx: float, dy: float, skill: SkillTemplate) -> HitResult:
    """矩形绝对范围"""
    rx = abs(skill.range_x)
    ry = abs(skill.range_y)
    hit = dx < rx and dy < ry
    if hit:
        return HitResult(True, _base_damage(skill), _control_type(skill), _control_frames(skill),
                         _knockback(skill), _launch_height(skill))
    return HitResult(False)


def _test_sector(dx: float, dy: float, skill: SkillTemplate, face: int,
                 ax: float, ay: float, tx: float, ty: float) -> HitResult:
    """扇形：角度在 [-angle/2, angle/2] 且距离 < radius"""
    r = skill.range_r
    angle = math.radians(skill.range_x)  # range_x 存角度(度)
    if r <= 0 or angle <= 0:
        return HitResult(False)
    # 向量夹角
    vx = (tx - ax) * face
    vy = ty - ay
    dist = math.hypot(vx, vy)
    if dist > r:
        return HitResult(False)
    dot = vx  # face 修正后，face 方向为正 x
    cos_angle = dot / max(1e-6, dist)
    if cos_angle < math.cos(angle / 2):
        return HitResult(False)
    return HitResult(True, _base_damage(skill), _control_type(skill), _control_frames(skill),
                     _knockback(skill), _launch_height(skill))


def _test_default(dx: float, dy: float, skill: SkillTemplate) -> HitResult:
    """兜底：小范围"""
    hit = dx < 100 and dy < 30
    if hit:
        return HitResult(True, _base_damage(skill), _control_type(skill), _control_frames(skill),
                         _knockback(skill), _launch_height(skill))
    return HitResult(False)


def _base_damage(skill: SkillTemplate) -> float:
    return skill.multiplier / 100.0 * 100  # 基础 100，倍率归一


def _control_type(skill: SkillTemplate) -> str:
    if not skill.has_control:
        return ""
    name = skill.name
    if any(kw in name for kw in ['击飞', '浮空', '上勾', '升龙']):
        return "launch"
    if any(kw in name for kw in ['眩晕', '晕眩', '定身', '石化', '麻痹']):
        return "stun"
    if any(kw in name for kw in ['击退', '推回', '拉回', '吸附', '位移']):
        return "displace"
    if any(kw in name for kw in ['冰冻', '冻结', '减速']):
        return "slow"
    return "control"


def _control_frames(skill: SkillTemplate) -> int:
    if not skill.has_control:
        return 0
    # 根据技能名/类型给基础帧数
    name = skill.name
    if any(kw in name for kw in ['眩晕', '晕眩', '定身', '石化']):
        return 20
    if any(kw in name for kw in ['击飞', '浮空', '上勾', '升龙']):
        return 30
    if any(kw in name for kw in ['击退', '推回', '拉回', '吸附']):
        return 15
    if any(kw in name for kw in ['冰冻', '冻结', '减速']):
        return 40
    return 15


def _knockback(skill: SkillTemplate) -> float:
    name = skill.name
    if any(kw in name for kw in ['击退', '推回']):
        return 200.0
    if any(kw in name for kw in ['拉回', '吸附']):
        return -200.0
    if any(kw in name for kw in ['击飞', '浮空']):
        return 100.0
    return 0.0


def _launch_height(skill: SkillTemplate) -> float:
    if any(kw in skill.name for kw in ['击飞', '浮空', '上勾', '升龙']):
        return -80.0
    return 0.0


# ===== 飞行道具推进与碰撞 =====

def advance_projectile(proj: Projectile, dt_frames: int = 1) -> bool:
    """
    推进飞行道具，返回是否存活。
    proj.vx, vy 为每帧位移。
    """
    proj.x += proj.vx * dt_frames
    proj.y += proj.vy * dt_frames
    proj.frames_alive += dt_frames
    # 超出最大射程
    max_dist = proj.range_x + 100
    if abs(proj.vx) * proj.frames_alive > max_dist:
        return False
    return True


def test_projectile_hit(proj: Projectile, target: Combatant) -> HitResult:
    """飞行道具碰撞判定"""
    dx = abs(target.x - proj.x)
    dy = abs(target.y - proj.y)
    if dx < proj.range_x and dy < proj.range_y:
        return HitResult(True, proj.damage, proj.control_type, 20, 0, 0)
    return HitResult(False)


def apply_hit_result(attacker: Combatant, target: Combatant, result: HitResult, face: int):
    """应用命中结果：伤害、控制、击退、浮空"""
    if not result.hit:
        return
    target.hp = max(0, target.hp - result.damage)
    target.action_state = ActionState.HIT

    if result.control_type:
        if result.control_type == "stun":
            target.stiff = True
            target.stiff_frames = result.control_frames
        elif result.control_type == "launch":
            target.height = result.launch_height
            target.action_state = ActionState.AIR
            target.stiff = True
            target.stiff_frames = result.control_frames
        elif result.control_type == "displace":
            knockback = result.knockback * face
            target.x += knockback
            target.stiff = True
            target.stiff_frames = result.control_frames
        elif result.control_type == "slow":
            # 减速：在 engine 中通过移动速度系数实现
            target.stiff = True  # 简化处理
            target.stiff_frames = result.control_frames


# ===== 连段/打断判定 =====

INTERRUPT_PRIORITY = {
    ActionState.IDLE: 0,
    ActionState.MOVE: 1,
    ActionState.J_ATTACK: 2,
    ActionState.KJ_ATTACK: 3,
    ActionState.SKILL: 4,
    ActionState.HIT: 5,
    ActionState.AIR: 6,
    ActionState.DEAD: 7,
}

def can_interrupt(current_state: ActionState, new_action: str, skill_priority: int = 0) -> bool:
    """
    判定新动作能否打断当前状态。
    通用规则：受击/浮空不可打断；普攻可被技能打断；技能前摇不可打断。
    """
    if current_state in (ActionState.HIT, ActionState.AIR, ActionState.DEAD):
        return False
    if current_state == ActionState.SKILL:
        return False  # 施法前摇/后摇不可打断（真服表现）
    if current_state in (ActionState.J_ATTACK, ActionState.KJ_ATTACK):
        return new_action == 'skill'  # 普攻可被技能取消
    return True


def combo_possible(last_skill: str, next_skill: str, skill_chain: Dict[str, str]) -> bool:
    """检查技能连段：last_skill 的 next_skill 是否匹配 next_skill"""
    return skill_chain.get(last_skill, '') == next_skill


def main():
    import argparse, json
    parser = argparse.ArgumentParser()
    parser.add_argument('--skill', required=True, help='技能模板 JSON')
    parser.add_argument('--attacker', required=True, help='攻击者状态 JSON')
    parser.add_argument('--target', required=True, help='目标状态 JSON')
    args = parser.parse_args()

    with open(args.skill) as f: skill = SkillTemplate(**json.load(f))
    with open(args.attacker) as f: atk = Combatant(**json.load(f))
    with open(args.target) as f: tgt = Combatant(**json.load(f))

    result = test_hit(atk, tgt, skill)
    print(json.dumps({
        'hit': result.hit,
        'damage': result.damage,
        'control': result.control_type,
        'frames': result.control_frames,
        'knockback': result.knockback,
        'launch': result.launch_height
    }, separators=(',', ':')))


if __name__ == '__main__':
    main()