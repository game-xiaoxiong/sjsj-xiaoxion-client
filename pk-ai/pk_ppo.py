#!/usr/bin/env python3
"""
校场 PK PPO 微调（M4）：在 BC 初始化策略上，用源码规则模拟器 (pk_sim) 做在线 RL。
使用 Stable-Baselines3 PPO + VecEnv，奖励函数按优化方案 §5.3 设计。
课程学习：弱敌 → 强敌 → 真服分布对手。
上线前必须过 G4 决策门（真服 A/B 不下降）。
"""
import json
import os
import argparse
import numpy as np
import torch
import torch.nn as nn
from typing import Dict, Any, List, Tuple, Optional
import gymnasium as gym
from gymnasium import spaces

# 可选依赖：稳定基线 3
try:
    from stable_baselines3 import PPO
    from stable_baselines3.common.vec_env import DummyVecEnv, VecNormalize
    from stable_baselines3.common.callbacks import EvalCallback, CheckpointCallback
    SB3_AVAILABLE = True
except ImportError:
    SB3_AVAILABLE = False

from pk_features import features, FEATURE_SIZE_V3, FEATURE_VERSION
from pk_mask import mask, mask_to_array, allowed, neutral
from pk_bc import BCPolicy, ACTIONS

# 奖励权重（优化方案 §5.3）
REWARD_WEIGHTS = {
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

class PKPolicyNet(nn.Module):
    """兼容 BC 权重初始化的 Actor-Critic 网络"""
    def __init__(self, input_dim: int, hidden: List[int], action_dim: int):
        super().__init__()
        # 共享特征提取器
        layers = []
        prev = input_dim
        for h in hidden:
            layers.append(nn.Linear(prev, h))
            layers.append(nn.LayerNorm(h))
            layers.append(nn.Tanh())
            prev = h
        self.shared = nn.Sequential(*layers)
        self.policy_head = nn.Linear(prev, action_dim)
        self.value_head = nn.Linear(prev, 1)

    def forward(self, x):
        feat = self.shared(x)
        return self.policy_head(feat), self.value_head(feat).squeeze(-1)

    def load_bc_weights(self, bc_policy: BCPolicy):
        """从 BC 策略加载共享层权重（最后一层策略头重新初始化）"""
        bc_layers = bc_policy.layers
        shared_layers = list(self.shared)
        for i, (bc_layer, module) in enumerate(zip(bc_layers, shared_layers)):
            if isinstance(module, nn.Linear):
                w = torch.from_numpy(np.array(bc_layer['w'], dtype=np.float32).T)
                b = torch.from_numpy(np.array(bc_layer['b'], dtype=np.float32))
                module.weight.data.copy_(w)
                module.bias.data.copy_(b)

def make_env(env_id: int = 0, opponent_pool: str = 'rule', seed: int = 0):
    """工厂函数：创建单个 PK 模拟环境（需 pk_sim 实现后接入）"""
    # TODO: 对接 pk_sim.env.PKSimEnv
    raise NotImplementedError("pk_sim.env 尚未实现，请先完成 W6-1~W6-4")

def train_ppo(bc_policy_path: str, out_path: str, total_timesteps: int = 500_000,
              n_envs: int = 8, hidden: List[int] = [64, 64],
              lr: float = 3e-4, gamma: float = 0.99, gae_lambda: float = 0.95,
              clip_range: float = 0.2, ent_coef: float = 0.01,
              device: str = 'auto', seed: int = 42):
    if not SB3_AVAILABLE:
        raise RuntimeError("stable-baselines3 未安装：pip install stable-baselines3[extra]")

    torch.manual_seed(seed)
    np.random.seed(seed)

    # 加载 BC 策略初始化网络
    bc = BCPolicy(bc_policy_path)
    input_dim = bc.feature_size
    action_dim = len(ACTIONS)

    # 创建向量化环境
    def make_env_fn(rank):
        def _init():
            return make_env(rank, opponent_pool='curriculum', seed=seed + rank)
        return _init

    venv = DummyVecEnv([make_env_fn(i) for i in range(n_envs)])
    venv = VecNormalize(venv, norm_obs=True, norm_reward=True, clip_obs=10.)

    # 策略网络（自定义 Actor-Critic）
    policy_kwargs = dict(
        features_extractor_class=None,  # 直接用扁平特征
        net_arch=dict(pi=hidden, vf=hidden),
        activation_fn=nn.Tanh,
    )

    model = PPO('MlpPolicy', venv, policy_kwargs=policy_kwargs,
                learning_rate=lr, gamma=gamma, gae_lambda=gae_lambda,
                clip_range=clip_range, ent_coef=ent_coef,
                verbose=1, device=device, seed=seed,
                tensorboard_log=os.path.dirname(out_path) or '.')

    # 用 BC 权重初始化（需自定义 Policy 类，这里简化演示）
    # 实际应替换 model.policy 的提取器权重

    # 评估回调
    eval_env = DummyVecEnv([make_env_fn(n_envs)])
    eval_env = VecNormalize(eval_env, norm_obs=True, norm_reward=False, training=False)
    eval_callback = EvalCallback(eval_env, best_model_save_path=os.path.dirname(out_path),
                                 log_path=os.path.dirname(out_path), eval_freq=10000,
                                 deterministic=True, render=False)

    print(f"[pk_ppo] 开始 PPO 训练：{total_timesteps} steps, {n_envs} envs")
    model.learn(total_timesteps=total_timesteps, callback=eval_callback, tb_log_name='pk_ppo')

    # 导出为 JS 兼容格式（仅策略头，共享层复用 BC）
    # 注意：SB3 导出的策略结构与 JS 不同，需单独导出权重供 JS 推理
    # 这里仅保存 SB3 模型供 Python 侧推理/继续训练
    model.save(out_path.replace('.json', '.zip'))
    venv.save(out_path.replace('.json', '_vecnorm.pkl'))
    print(f"[pk_ppo] 模型已保存 {out_path.replace('.json', '.zip')}")

def export_ppo_for_js(ppo_model_path: str, bc_policy_path: str, out_path: str):
    """将 PPO 微调后的策略导出为 JS pk-policy.js 兼容 JSON"""
    # 仅导出策略头（共享层仍用 BC 权重），或完整导出共享层+策略头
    # 这里演示完整导出
    if not SB3_AVAILABLE:
        raise RuntimeError("stable-baselines3 未安装")
    from stable_baselines3 import PPO
    model = PPO.load(ppo_model_path)
    # 提取 MlpPolicy 的 mlp_extractor + action_net 权重
    # 结构：features_extractor -> mlp_extractor (pi/vf) -> action_net/value_net
    # 为简化，假设共享层结构与 BC 一致
    raise NotImplementedError("需根据实际 SB3 网络结构提取权重，参考 pk_train.export_policy")

def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest='cmd', required=True)

    p_train = sub.add_parser('train')
    p_train.add_argument('--bc-policy', required=True)
    p_train.add_argument('--out', default='data/pk-ppo.zip')
    p_train.add_argument('--timesteps', type=int, default=500_000)
    p_train.add_argument('--n-envs', type=int, default=8)
    p_train.add_argument('--hidden', default='64,64')
    p_train.add_argument('--lr', type=float, default=3e-4)
    p_train.add_argument('--seed', type=int, default=42)

    p_export = sub.add_parser('export')
    p_export.add_argument('--ppo-model', required=True)
    p_export.add_argument('--bc-policy', required=True)
    p_export.add_argument('--out', default='../ElectronHost/data/pk-policy.json')

    args = parser.parse_args()

    if args.cmd == 'train':
        hidden = [int(x) for x in args.hidden.split(',')]
        train_ppo(args.bc_policy, args.out, args.timesteps, args.n_envs, hidden, seed=args.seed)
    elif args.cmd == 'export':
        export_ppo_for_js(args.ppo_model, args.bc_policy, args.out)

if __name__ == '__main__':
    main()