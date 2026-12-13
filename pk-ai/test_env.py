#!/usr/bin/env python3
"""测试 PK 环境"""
from pk_sim.env import PKEnv, load_env_config
import numpy as np

config = load_env_config('config/env_config.example.json')
env = PKEnv(config)

obs, info = env.reset()
print('Reset OK')
print('Obs shape:', obs.shape, 'dtype:', obs.dtype)
print('Obs range: [{:.3f}, {:.3f}]'.format(obs.min(), obs.max()))

# Test a few steps
for i in range(10):
    mask_arr = env.get_action_mask()
    valid = np.where(mask_arr)[0]
    action = int(np.random.choice(valid))
    obs, reward, terminated, truncated, info = env.step(action)
    print('Step {}: action={}, reward={:.3f}, term={}, trunc={}, me_hp={}, en_hp={}'.format(
        i, action, reward, terminated, truncated, info.get('me_hp'), info.get('enemy_hp')))
    if terminated or truncated:
        print('Episode done:', info.get('result'))
        break

env.close()
print('Environment test passed!')
