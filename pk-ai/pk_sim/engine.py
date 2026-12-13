#!/usr/bin/env python3
"""
校场 PK 动力学骨架（W6-1）：位置/朝向/动作状态/硬直/浮空/技能前摇后摇。
单步推进与真服回放时序对齐（抽样校验）。
"""
import json
import math
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Any, Tuple
from enum import IntEnum

FRAME_MS = 33  # 30fps

class ActionState(IntEnum):
    IDLE = 0
    MOVE = 1
    J_ATTACK = 2
    KJ_ATTACK = 3
    SKILL = 4
    HIT = 5
    AIR = 6
    DEAD = 7

class FaceDir(IntEnum):
    LEFT = -1
    RIGHT = 1

@dataclass
class SkillTemplate:
    id: int
    name: str
    hit_test_method: int  # 0=默认, 1=线性, 2=圆形
    x: float = 0
    y: float = 0
    range_x: float = 0
    range_y: float = 0
    range_r: float = 0
    hit_delay: int = 0      # 前摇帧数
    cool_time: int = 0      # CD 毫秒
    consume_mp: float = 0
    consume_type: int = 0
    prev_action: str = ""
    next_skill: str = ""
    cast_by_key: bool = True
    multiplier: float = 1.0
    has_control: bool = False

@dataclass
class SkillInstance:
    template: SkillTemplate
    cd_remaining: int = 0
    cast_frame: int = -1    # 开始施法的帧
    hit_frame: int = -1     # 判定命中的帧

@dataclass
class Projectile:
    id: int
    owner: int              # 0=我方, 1=敌方
    x: float
    y: float
    vx: float
    vy: float
    range_x: float
    range_y: float
    range_z: float
    damage: float = 0
    control_type: str = ""  # 眩晕/击飞/浮空等
    frames_alive: int = 0

@dataclass
class Combatant:
    id: int
    soul_id: int
    level: int
    x: float = 500.0
    y: float = 300.0
    face: FaceDir = FaceDir.RIGHT
    hp: float = 10000
    max_hp: float = 10000
    mp: float = 1000
    max_mp: float = 1000
    action_state: ActionState = ActionState.IDLE
    act_id: int = 0
    cur_skill_id: int = 0
    height: float = 0.0          # <0 表示空中
    stiff: bool = False
    stiff_frames: int = 0
    skills: Dict[int, SkillInstance] = field(default_factory=dict)  # slot -> instance
    attack_ready: bool = True
    j_cooldown: int = 0
    kj_cooldown: int = 0
    buff_act_id: int = 0
    buff_soul_id: int = 0
    social: int = 0
    map_id: int = 0

    def is_alive(self) -> bool:
        return self.hp > 0

    def can_cast(self, slot: int) -> bool:
        sk = self.skills.get(slot)
        return sk is not None and sk.cd_remaining <= 0 and self.mp >= sk.template.consume_mp

class PKEngine:
    """校场战斗模拟核心：离散帧推进，确定性"""
    def __init__(self, seed: int = 0):
        self.frame = 0
        self.rng = self._make_rng(seed)
        self.me: Optional[Combatant] = None
        self.enemy: Optional[Combatant] = None
        self.projectiles: List[Projectile] = []
        self.grid: Optional[Dict] = None
        self.cell_w: float = 10.0
        self.cell_h: float = 12.0
        self.history: List[Dict] = []  # 回放记录

    def _make_rng(self, seed: int):
        a = (seed & 0xFFFFFFFF) or 1
        def rand():
            nonlocal a
            a = (a + 0x6D2B79F5) & 0xFFFFFFFF
            t = (a ^ (a >> 15)) * 1 & 0xFFFFFFFF
            t = (t + ((t ^ (t >> 7)) * 61 & 0xFFFFFFFF)) ^ t
            return ((t ^ (t >> 14)) & 0xFFFFFFFF) / 4294967296
        return rand

    def setup(self, me_profile: Dict, enemy_profile: Dict, grid_data: Optional[Dict] = None):
        """从配置初始化双方"""
        self.me = self._create_combatant(me_profile, 0, 500, 300, FaceDir.RIGHT, 1)
        self.enemy = self._create_combatant(enemy_profile, 1, 900, 300, FaceDir.LEFT, 2)
        if grid_data:
            self.grid = grid_data
            self.cell_w = grid_data.get('c', [10, 12])[0]
            self.cell_h = grid_data.get('c', [10, 12])[1]

    def _create_combatant(self, profile: Dict, side: int, x: float, y: float,
                          face: FaceDir, social: int) -> Combatant:
        c = Combatant(
            id=1000 + side,
            soul_id=profile.get('soulId', 0),
            level=profile.get('level', 60),
            x=x, y=y, face=face, social=social
        )
        c.max_hp = profile.get('stats', {}).get('hpMax', 10000)
        c.hp = c.max_hp
        c.max_mp = profile.get('stats', {}).get('mpMax', 1000)
        c.mp = c.max_mp
        # 技能槽
        for slot_info in profile.get('slots', []):
            slot = slot_info.get('slot', 0)
            if not (1 <= slot <= 6):
                continue
            for sk_data in slot_info.get('skills', []):
                tmpl = SkillTemplate(
                    id=sk_data.get('id', 0),
                    name=sk_data.get('name', ''),
                    hit_test_method=sk_data.get('hitTestMethod', 0),
                    x=sk_data.get('x', 0),
                    y=sk_data.get('y', 0),
                    range_x=sk_data.get('rangeX', 0),
                    range_y=sk_data.get('rangeY', 0),
                    range_r=sk_data.get('rangeR', 0),
                    hit_delay=sk_data.get('hitDelay', 0),
                    cool_time=sk_data.get('coolTime', 0),
                    consume_mp=sk_data.get('consumeMP', 0),
                    consume_type=sk_data.get('consumeType', 0),
                    prev_action=sk_data.get('prevAction', ''),
                    next_skill=sk_data.get('nextSkill', ''),
                    cast_by_key=sk_data.get('castByKey', False),
                )
                c.skills[slot] = SkillInstance(template=tmpl)
                break  # 只取第一个技能
        return c

    def step(self, me_action: Dict, enemy_action: Dict) -> Dict:
        """单帧推进：输入双方动作，返回新观测"""
        self.frame += 1
        # 1. 处理 CD 递减
        self._update_cooldowns()
        # 2. 处理施法前摇/判定
        self._process_casting()
        # 3. 应用移动/攻击动作
        self._apply_action(self.me, me_action)
        self._apply_action(self.enemy, enemy_action)
        # 4. 推进飞行道具
        self._update_projectiles()
        # 5. 碰撞判定
        self._resolve_collisions()
        # 6. 硬直/浮空衰减
        self._update_status()
        # 7. 生成观测
        obs = self._get_observation()
        self.history.append(obs)
        return obs

    def _update_cooldowns(self):
        for c in (self.me, self.enemy):
            for sk in c.skills.values():
                if sk.cd_remaining > 0:
                    sk.cd_remaining -= FRAME_MS
            if c.j_cooldown > 0:
                c.j_cooldown -= FRAME_MS
            if c.kj_cooldown > 0:
                c.kj_cooldown -= FRAME_MS

    def _process_casting(self):
        for c in (self.me, self.enemy):
            for sk in c.skills.values():
                if sk.cast_frame >= 0:
                    elapsed = self.frame - sk.cast_frame
                    if elapsed >= sk.template.hit_delay and sk.hit_frame < 0:
                        sk.hit_frame = self.frame
                        # 产生飞行道具或即时判定
                        self._spawn_projectile(c, sk)
                    if elapsed > sk.template.hit_delay + 30:  # 后摇结束
                        sk.cast_frame = -1
                        sk.hit_frame = -1
                        sk.cd_remaining = sk.template.cool_time

    def _spawn_projectile(self, owner: Combatant, sk: SkillInstance):
        """根据技能模板生成飞行道具或即时伤害"""
        tmpl = sk.template
        face = 1 if owner.face == FaceDir.RIGHT else -1
        if tmpl.hit_test_method == 2:
            # 圆形/自心判定：即时生效
            self._instant_hit(owner, tmpl)
        else:
            # 线性/扇形：生成飞行道具
            proj = Projectile(
                id=len(self.projectiles) + 1,
                owner=0 if owner is self.me else 1,
                x=owner.x + tmpl.x * face,
                y=owner.y + tmpl.y,
                vx=face * 20.0,  # 每帧像素
                vy=0,
                range_x=tmpl.range_x,
                range_y=tmpl.range_y,
                range_z=tmpl.range_z,
                damage=tmpl.multiplier / 100.0 * owner.level * 10,
                control_type="control" if tmpl.has_control else ""
            )
            self.projectiles.append(proj)

    def _instant_hit(self, owner: Combatant, tmpl: SkillTemplate):
        target = self.enemy if owner is self.me else self.me
        dx = abs(target.x - owner.x)
        dy = abs(target.y - owner.y)
        hit = False
        if tmpl.hit_test_method == 2:
            r = tmpl.range_r
            hit = r > 0 and dx * dx + dy * dy < r * r * 0.7
        elif tmpl.hit_test_method == 1:
            rx = abs(tmpl.x + tmpl.range_x) - 12
            ry = max(12, abs(tmpl.range_y) / 2 - 5)
            hit = dx < rx and dy < ry
        else:
            hit = dx < 100 and dy < 30
        if hit:
            self._apply_damage(owner, target, tmpl)

    def _apply_action(self, c: Combatant, action: Dict):
        if not c.is_alive():
            return
        move_x = int(action.get('moveX', 0))
        move_y = int(action.get('moveY', 0))
        attack = action.get('attack', 'wait')
        skill_slot = int(action.get('skillSlot', 0))

        # 移动
        if move_x or move_y:
            if self._can_move(c, move_x, move_y):
                c.x += move_x * 24
                c.y += move_y * 18
                c.face = FaceDir.RIGHT if move_x > 0 else (FaceDir.LEFT if move_x < 0 else c.face)
                c.action_state = ActionState.MOVE

        # 攻击
        if attack == 'j' and c.attack_ready:
            c.action_state = ActionState.J_ATTACK
            c.attack_ready = False
            c.j_cooldown = 500  # 普攻 CD
            self._melee_hit(c, 1.0)
        elif attack == 'kj' and c.attack_ready:
            c.action_state = ActionState.KJ_ATTACK
            c.attack_ready = False
            c.kj_cooldown = 800
            self._melee_hit(c, 1.2)
        elif attack == 'skill' and c.can_cast(skill_slot):
            sk = c.skills[skill_slot]
            sk.cast_frame = self.frame
            sk.hit_frame = -1
            c.cur_skill_id = sk.template.id
            c.action_state = ActionState.SKILL
            c.mp -= sk.template.consume_mp

    def _can_move(self, c: Combatant, mx: int, my: int) -> bool:
        if not self.grid or not self.grid.get('available'):
            return True
        tx = c.x + (mx * 24 if mx else 0)
        ty = c.y + (my * 18 if my else 0)
        cx = int(c.x // self.cell_w) - self.grid.get('originX', 0)
        cy = int(c.y // self.cell_h) - self.grid.get('originY', 0)
        gx = int(tx // self.cell_w) - cx + 2
        gy = int(ty // self.cell_h) - cy + 2
        rows = self.grid.get('r', [])
        if 0 <= gy < len(rows):
            row = rows[gy]
            if 0 <= gx < len(row):
                return row[gx] != '1'
        return True

    def _melee_hit(self, attacker: Combatant, multiplier: float):
        target = self.enemy if attacker is self.me else self.me
        dx = abs(target.x - attacker.x)
        dy = abs(target.y - attacker.y)
        # J/KJ 判定范围
        j_range = 45
        if attacker.action_state == ActionState.KJ_ATTACK:
            j_range = 120
        if dy <= 12 and dx <= j_range:
            dmg = attacker.level * 5 * multiplier
            self._apply_damage(attacker, target, None, dmg)

    def _apply_damage(self, attacker: Combatant, target: Combatant,
                      skill: Optional[SkillTemplate] = None, raw_dmg: float = 0):
        dmg = raw_dmg or (attacker.level * 10 * (skill.multiplier / 100.0 if skill else 1.0))
        target.hp = max(0, target.hp - dmg)
        target.action_state = ActionState.HIT
        if skill and skill.has_control:
            target.stiff = True
            target.stiff_frames = 20
            if '击飞' in skill.name or '浮空' in skill.name:
                target.height = -50
                target.action_state = ActionState.AIR

    def _update_projectiles(self):
        alive = []
        for p in self.projectiles:
            p.x += p.vx
            p.y += p.vy
            p.frames_alive += 1
            # 超出范围消失
            if abs(p.vx) * p.frames_alive > p.range_x + 100:
                continue
            # 碰撞检测
            target = self.enemy if p.owner == 0 else self.me
            dx = abs(target.x - p.x)
            dy = abs(target.y - p.y)
            if dx < p.range_x and dy < p.range_y:
                target.hp = max(0, target.hp - p.damage)
                if p.control_type:
                    target.stiff = True
                    target.stiff_frames = 30
                    target.height = -30
                    target.action_state = ActionState.AIR
            else:
                alive.append(p)
        self.projectiles = alive

    def _resolve_collisions(self):
        # 简单的推挤分离
        pass

    def _update_status(self):
        for c in (self.me, self.enemy):
            if c.stiff_frames > 0:
                c.stiff_frames -= 1
                if c.stiff_frames == 0:
                    c.stiff = False
            if c.height < 0:
                c.height += 5  # 重力下落
                if c.height >= 0:
                    c.height = 0
                    c.action_state = ActionState.IDLE

    def _get_observation(self) -> Dict:
        return {
            'frame': self.frame,
            'me': {
                'x': self.me.x, 'y': self.me.y, 'hp': self.me.hp, 'max_hp': self.me.max_hp,
                'mp': self.me.mp, 'face': self.me.face, 'action': self.me.action_state,
                'skill': self.me.cur_skill_id, 'height': self.me.height, 'stiff': self.me.stiff,
                'j_cd': self.me.j_cooldown, 'kj_cd': self.me.kj_cooldown
            },
            'enemy': {
                'x': self.enemy.x, 'y': self.enemy.y, 'hp': self.enemy.hp, 'max_hp': self.enemy.max_hp,
                'face': self.enemy.face, 'action': self.enemy.action_state,
                'skill': self.enemy.cur_skill_id, 'height': self.enemy.height, 'stiff': self.enemy.stiff
            },
            'projectiles': len(self.projectiles)
        }

    def is_done(self) -> bool:
        return not self.me.is_alive() or not self.enemy.is_alive() or self.frame > 2700  # 90s 上限

    def get_result(self) -> str:
        if not self.me.is_alive() and not self.enemy.is_alive():
            return 'draw'
        if not self.me.is_alive():
            return 'loss'
        if not self.enemy.is_alive():
            return 'win'
        return 'timeout'

def main():
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument('--me', required=True, help='我方配置 JSON')
    parser.add_argument('--enemy', required=True, help='敌方配置 JSON')
    parser.add_argument('--grid', help='网格 JSON')
    parser.add_argument('--seed', type=int, default=0)
    parser.add_argument('--max-frames', type=int, default=2700)
    args = parser.parse_args()

    with open(args.me) as f: me = json.load(f)
    with open(args.enemy) as f: enemy = json.load(f)
    grid = json.load(open(args.grid)) if args.grid else None

    engine = PKEngine(args.seed)
    engine.setup(me, enemy, grid)

    # 简单演示：双方原地普攻
    for _ in range(args.max_frames):
        obs = engine.step({'attack': 'wait'}, {'attack': 'wait'})
        if engine.is_done():
            break
    print(f"Result: {engine.get_result()} at frame {engine.frame}")

if __name__ == '__main__':
    main()