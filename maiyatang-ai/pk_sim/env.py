#!/usr/bin/env python3
"""
校场 PK Gymnasium 环境封装（W6-4）：reset/step、动作掩码、奖励、固定种子。
兼容 Stable-Baselines3 PPO 训练。
"""
import json
import os
import numpy as np
import gymnasium as gym
from gymnasium import spaces
from typing import Dict, List, Optional, Any, Tuple
from dataclasses import dataclass

from .engine import PKEngine, Combatant, SkillTemplate, FaceDir, ActionState, FRAME_MS
from .combat import test_hit, HitResult, apply_hit_result
from .skills import load_templates_json, get_skill_templates_for_profile
from pk_features import features, FEATURE_SIZE_V3, is_compact
from pk_mask import mask, mask_to_array, allowed, neutral

ACTIONS = ['wait', 'up', 'down', 'left', 'right', 'j', 'kj',
           'skill1', 'skill2', 'skill3', 'skill4', 'skill5', 'skill6']
ACTION_TO_IDX = {a: i for i, a in enumerate(ACTIONS)}
IDX_TO_ACTION = {i: a for a, i in ACTION_TO_IDX.items()}


@dataclass
class PKEnvConfig:
    me_profile: Dict
    enemy_pool: List[Dict]           # 对手池，每轮随机抽样
    skill_templates: Dict[int, Dict[int, SkillTemplate]]
    grid_data: Optional[Dict] = None
    max_frames: int = 2700           # 90s 上限
    frame_skip: int = 1              # 每 step 推进帧数
    reward_weights: Optional[Dict] = None
    seed: int = 0


DEFAULT_REWARD_WEIGHTS = {
    'win': 10.0,
    'damage_dealt': 0.001,
    'damage_taken': -0.002,
    'survival': 0.01,
    'skill_hit': 0.5,
    'skill_miss': -0.3,
    'dodge_success': 0.8,
    'action_valid': 0.05,
    'action_invalid': -0.5,
    'time_penalty': -0.001,
}


class PKEnv(gym.Env):
    metadata = {'render_modes': ['human', 'rgb_array'], 'render_fps': 30}

    def __init__(self, config: PKEnvConfig):
        super().__init__()
        self.config = config
        self.engine = PKEngine(config.seed)
        self.frame_skip = config.frame_skip
        self.max_frames = config.max_frames
        self.reward_weights = config.reward_weights or DEFAULT_REWARD_WEIGHTS

        # 观测空间：55 维紧凑特征向量
        self.observation_space = spaces.Box(
            low=-2.0, high=2.0, shape=(FEATURE_SIZE_V3,), dtype=np.float32
        )
        # 动作空间：13 个离散动作
        self.action_space = spaces.Discrete(len(ACTIONS))

        # 内部状态
        self.current_enemy_idx = 0
        self.prev_me_hp = 0
        self.prev_enemy_hp = 0
        self.total_damage_dealt = 0
        self.total_damage_taken = 0
        self.skill_attempts = 0
        self.skill_hits = 0
        self.invalid_actions = 0
        self.episode_frames = 0

    def reset(self, *, seed: Optional[int] = None, options: Optional[Dict] = None) -> Tuple[np.ndarray, Dict]:
        super().reset(seed=seed)
        if seed is not None:
            self.engine = PKEngine(seed)

        # 选敌
        enemy_profile = self.config.enemy_pool[self.current_enemy_idx % len(self.config.enemy_pool)]
        self.current_enemy_idx += 1

        # 获取技能模板
        me_skills = get_skill_templates_for_profile(self.config.me_profile, self.config.skill_templates)
        enemy_skills = get_skill_templates_for_profile(enemy_profile, self.config.skill_templates)

        # 注入技能到 profile
        me_profile = self.config.me_profile.copy()
        me_profile['slots'] = [{'slot': s, 'skills': [{'id': sk.id, 'name': sk.name}]} for s, sk in me_skills.items()]
        enemy_profile = enemy_profile.copy()
        enemy_profile['slots'] = [{'slot': s, 'skills': [{'id': sk.id, 'name': sk.name}]} for s, sk in enemy_skills.items()]

        self.engine.setup(me_profile, enemy_profile, self.config.grid_data)

        self.prev_me_hp = self.engine.me.hp
        self.prev_enemy_hp = self.engine.enemy.hp
        self.total_damage_dealt = 0
        self.total_damage_taken = 0
        self.skill_attempts = 0
        self.skill_hits = 0
        self.invalid_actions = 0
        self.episode_frames = 0

        obs = self._get_obs()
        return obs, {}

    def step(self, action_idx: int) -> Tuple[np.ndarray, float, bool, bool, Dict]:
        # 动作掩码检查
        compact_obs = self._get_compact_obs()
        m = mask(compact_obs)
        mask_arr = mask_to_array(m)

        if not mask_arr[action_idx]:
            self.invalid_actions += 1
            # 非法动作：替换为 wait 并给惩罚
            action_idx = 0

        me_action = self._idx_to_action_dict(action_idx)
        enemy_action = self._enemy_ai_action()

        # 推进帧
        total_reward = 0.0
        for _ in range(self.frame_skip):
            self.engine.step(me_action, enemy_action)
            self.episode_frames += 1
            total_reward += self._compute_step_reward(me_action)
            if self.engine.is_done():
                break

        terminated = self.engine.is_done()
        truncated = self.episode_frames >= self.max_frames
        obs = self._get_obs()
        info = self._get_info()

        return obs, total_reward, terminated, truncated, info

    def _idx_to_action_dict(self, idx: int) -> Dict:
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

    def _enemy_ai_action(self) -> Dict:
        """简单规则 AI：靠近 -> 普攻/技能"""
        if not self.engine.enemy or not self.engine.enemy.is_alive():
            return {'moveX': 0, 'moveY': 0, 'attack': 'wait', 'skillSlot': 0}

        dx = self.engine.me.x - self.engine.enemy.x
        dy = self.engine.me.y - self.engine.enemy.y
        adx, ady = abs(dx), abs(dy)

        # 移动靠近
        move_x = 0
        move_y = 0
        if adx > 100:
            move_x = 1 if dx > 0 else -1
        elif ady > 20:
            move_y = 1 if dy > 0 else -1

        # 攻击决策
        attack = 'wait'
        skill_slot = 0
        if adx <= 45 and ady <= 12:
            attack = 'j'
        elif adx <= 120 and ady <= 12:
            attack = 'kj'
        else:
            # 尝试技能
            for slot in range(1, 7):
                sk = self.engine.enemy.skills.get(slot)
                if sk and sk.cd_remaining <= 0:
                    tmpl = sk.template
                    if tmpl.hit_test_method == 2:
                        if adx * adx + ady * ady < (tmpl.range_r ** 2) * 0.7:
                            attack = 'skill'
                            skill_slot = slot
                            break
                    elif tmpl.hit_test_method == 1:
                        rx = abs(tmpl.x + tmpl.range_x) - 12
                        ry = max(12, abs(tmpl.range_y) / 2 - 5)
                        if adx < rx and ady < ry:
                            attack = 'skill'
                            skill_slot = slot
                            break

        return {'moveX': move_x, 'moveY': move_y, 'attack': attack, 'skillSlot': skill_slot}

    def _get_compact_obs(self) -> Dict:
        """构造紧凑观测（v3 格式）供 mask/features 使用"""
        if not self.engine.me or not self.engine.enemy:
            return {}

        me = self.engine.me
        en = self.engine.enemy

        # 技能就绪信息
        rd = []
        for slot in range(1, 7):
            sk = me.skills.get(slot)
            if sk:
                tmpl = sk.template
                method = tmpl.hit_test_method
                reach = tmpl.range_r if method == 2 else (abs(tmpl.x) + tmpl.range_x)
                ry = tmpl.range_y
                mult = tmpl.multiplier
                ctrl = 1 if tmpl.has_control else 0
                rd.append([slot, method, reach, ry, mult, ctrl])

        # 飞行道具
        hz = []
        for p in self.engine.projectiles:
            hz.append([1 if p.owner == 0 else -1, p.vx, p.x, p.y, p.range_x, p.range_y])

        # 网格
        grid = self.config.grid_data or {'available': False}

        ax = abs(en.x - me.x)
        ay = abs(en.y - me.y)
        j_range = 45
        kj_range = 120

        return {
            'v': 3,
            'mk': 'sim',
            't': self.episode_frames * FRAME_MS,
            'r': self.engine.frame // 60,
            'me': [
                me.hp / max(1, me.max_hp) * 100,  # hp%
                me.mp / max(1, me.max_mp) * 100,  # mp%
                en.hp / max(1, en.max_hp) * 100,  # en hp%
                -1,  # en mp% unknown
                me.face.value,
                me.action_state.value,
                me.height,
                1.0 if me.stiff else 0.0,
                me.j_cooldown,
                me.kj_cooldown
            ],
            'en': [
                en.x - me.x,  # 相对 dx
                en.y - me.y,  # 相对 dy
                en.hp / max(1, en.max_hp) * 100,
                en.face.value,
                en.action_state.value,
                en.skill if hasattr(en, 'skill') else 0,
                en.height,
                1.0 if en.stiff else 0.0,
                en.x - me.x,  # skillRangeX placeholder
                en.y - me.y,  # skillRangeY placeholder
                100,  # enemy skill multiplier placeholder
                0   # enemy skill control placeholder
            ],
            'rd': rd,
            'hz': hz,
            'g': grid,
            'k': [j_range, kj_range],
            'c': 1,
            'ar': 1
        }

    def _get_obs(self) -> np.ndarray:
        compact = self._get_compact_obs()
        if not compact:
            return np.zeros(FEATURE_SIZE_V3, dtype=np.float32)
        feat = features(compact)
        return np.array(feat, dtype=np.float32)

    def _compute_step_reward(self, me_action: Dict) -> float:
        if not self.engine.me or not self.engine.enemy:
            return 0.0

        reward = 0.0
        w = self.reward_weights

        # 存活奖励
        reward += w['survival']

        # 时间惩罚
        reward += w['time_penalty']

        # 伤害变化
        dmg_dealt = self.prev_enemy_hp - self.engine.enemy.hp
        dmg_taken = self.prev_me_hp - self.engine.me.hp
        if dmg_dealt > 0:
            reward += w['damage_dealt'] * dmg_dealt
        if dmg_taken > 0:
            reward += w['damage_taken'] * dmg_taken
        self.total_damage_dealt += dmg_dealt
        self.total_damage_taken += dmg_taken
        self.prev_me_hp = self.engine.me.hp
        self.prev_enemy_hp = self.engine.enemy.hp

        # 动作合规奖励
        compact = self._get_compact_obs()
        m = mask(compact)
        norm_action = {
            'moveX': me_action.get('moveX', 0),
            'moveY': me_action.get('moveY', 0),
            'attack': me_action.get('attack', 'wait'),
            'skillSlot': me_action.get('skillSlot', 0)
        }
        if allowed(m, norm_action):
            reward += w['action_valid']
        else:
            reward += w['action_invalid']

        # 技能命中/空放（简化：下一帧检查）
        if me_action.get('attack') == 'skill':
            self.skill_attempts += 1
            # 这里无法直接知道是否命中，留给下一帧或回调

        return reward

    def _get_info(self) -> Dict:
        if not self.engine.me or not self.engine.enemy:
            return {}
        result = self.engine.get_result() if self.engine.is_done() else 'ongoing'
        return {
            'result': result,
            'frames': self.episode_frames,
            'me_hp': self.engine.me.hp,
            'enemy_hp': self.engine.enemy.hp,
            'damage_dealt': self.total_damage_dealt,
            'damage_taken': self.total_damage_taken,
            'invalid_actions': self.invalid_actions,
            'skill_hit_rate': self.skill_hits / max(1, self.skill_attempts)
        }

    def get_action_mask(self) -> np.ndarray:
        """供 SB3 的 MaskablePPO 使用"""
        compact = self._get_compact_obs()
        m = mask(compact)
        return mask_to_array(m)

    def render(self):
        if self.render_mode == 'human':
            print(f"Frame {self.episode_frames}: me_hp={self.engine.me.hp if self.engine.me else 0}, "
                  f"en_hp={self.engine.enemy.hp if self.engine.enemy else 0}")

    def close(self):
        pass


def make_pk_env(config: PKEnvConfig) -> PKEnv:
    """工厂函数，供 DummyVecEnv 使用"""
    return PKEnv(config)


def load_env_config(config_path: str) -> PKEnvConfig:
    """从 JSON 加载环境配置"""
    with open(config_path, 'r', encoding='utf-8') as f:
        data = json.load(f)

    skill_templates = load_templates_json(data['skill_templates_path'])

    return PKEnvConfig(
        me_profile=data['me_profile'],
        enemy_pool=data['enemy_pool'],
        skill_templates=skill_templates,
        grid_data=data.get('grid_data'),
        max_frames=data.get('max_frames', 2700),
        frame_skip=data.get('frame_skip', 1),
        reward_weights=data.get('reward_weights'),
        seed=data.get('seed', 0)
    )


def main():
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument('--config', required=True, help='环境配置 JSON')
    parser.add_argument('--steps', type=int, default=100, help='测试步数')
    args = parser.parse_args()

    config = load_env_config(args.config)
    env = PKEnv(config)

    obs, _ = env.reset()
    print(f"Obs shape: {obs.shape}, dtype: {obs.dtype}")

    for i in range(args.steps):
        mask_arr = env.get_action_mask()
        valid_actions = np.where(mask_arr)[0]
        action = np.random.choice(valid_actions)
        obs, reward, terminated, truncated, info = env.step(action)
        if i % 20 == 0:
            print(f"Step {i}: action={ACTIONS[action]}, reward={reward:.3f}, "
                  f"me_hp={info.get('me_hp')}, en_hp={info.get('enemy_hp')}")
        if terminated or truncated:
            print(f"Episode done: {info.get('result')}, frames={info.get('frames')}")
            obs, _ = env.reset()

    env.close()


if __name__ == '__main__':
    main()