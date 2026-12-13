# pk_sim: 源码规则校场模拟器（M3）
# 核心模块：
#   engine.py     - 动力学骨架：位置/朝向/动作状态/硬直/浮空/技能前摇后摇
#   combat.py     - 命中与弹道：范围判定、飞行道具、打断、浮空
#   skills.py     - 技能数据：从 maiyatang-knowledge.json + 游戏配置抽 CD/范围/倍率
#   env.py        - Gymnasium 封装：reset/step、动作掩码、奖励、固定种子
#   calibrate.py  - 保真度校准：用回放统计 DPS、技能命中率、平均战斗时长对齐