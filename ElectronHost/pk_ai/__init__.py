"""校场 PK 离线训练包：特征/动作、源码规则模拟器、行为克隆与 PPO。

与线上实现共用同一套规范：
- 特征：ElectronHost/src/pk-obs.js 的 40 维（pk_features.py 逐位镜像）
- 动作：13 个宏动作（pk_actions.py），掩码来自 pk_mask.py / src/pk-mask.js
- 策略导出：data/pk-policy.json，可由 src/pk-policy.js 在 JS 内推理
"""
