# M2 / M3 实施报告（BC 策略 + 源码规则模拟器 + PPO）

> 分支：`pk/261205-M2`　日期：2026-12-05
> M2：特征/动作规范、源码规则 PvP 模拟器、BC 训练与导出、JS 策略推理、hybrid 回退
> M3：numpy PPO、BC 预热、离线评测、策略文件下发

## 1. 完成内容

| 模块 | 文件 | 说明 |
|---|---|---|
| 紧凑观测 v2 | `src/pk-obs.js`、`docs/pk-obs-schema-v2.md` | 增加 `ar`（攻击就绪）；特征升到 43 维并保留全部 5 个网格方向 |
| 特征/动作规范 | `pk_ai/pk_features.py`、`pk_ai/pk_actions.py` | 与 JS 逐位一致；13 个宏动作（wait/四向/J/KJ/技能1~6） |
| 模拟器 | `pk_ai/pk_sim.py` | 源码规则蒸馏：技能范围/倍率/CD/耗蓝取自知识库；移动/前摇/命中/硬直/控制；互为规则与脚本对手；可生成示范与评测 |
| BC | `pk_ai/pk_bc.py` | 40→64→13 单隐层，Adam+CE；按场次切分验证集；支持模拟示范和真服回放导入；导出 JS 可用 JSON |
| PPO | `pk_ai/pk_ppo.py` | numpy 实现（无 torch/gym）；43→64→13 actor + 价值头；BC 权重预热；动作掩码；GAE/裁剪/熵 |
| JS 推理 | `src/pk-policy.js` | 版本/形状校验；掩码内 argmax；置信度阈值；hybrid 回退规则 |
| 桥接入 | `src/pk-agent-bridge.js` | plan 下发策略权重；`policyMode=bc/hybrid`；回放 `s=policy`；统计策略命中率/置信度/回退 |
| 主进程 | `src/main.js` | 读取 `data/pk-policy.json`（mtime 缓存），随 plan 下发 |
| 工具 | `tools/test-pk-policy.js`、`package.json` | 特征/掩码/策略一致性；`npm run test:pk`、`npm run test:pk:ai` |

## 2. 关键设计

- **训练与上线同构**：特征（43 维）、动作（13 个）、掩码（JS/Python）三处一致，且有逐位比对测试。
- **只学“可决策时刻”**：模拟示范跳过施法/硬直中的等待，避免 77% 的 wait 把策略带偏。
- **BC 兜底而不是替代**：`hybrid` 在置信度低于阈值时回退规则大脑；`bc` 失败也有 Hook 掩码与执行器校验。
- **PPO 从 BC 预热**：actor 结构与 BC 一致，`--init` 直接加载 BC 权重，避免从随机策略冷启动。

## 3. 实测结果（源码规则模拟器）

环境：`maiyatang-knowledge.json` 中 148 武魂随机对位；每局上限 60 秒；对规则对手 40~60 局。

| 配置 | 动作准确率（验证集） | 对规则胜率 | 对脚本胜率 |
|---|---|---|---|
| 规则大脑（基线） | — | 27.5%~36.7% | 100% |
| BC（200 局示范 / 100 epoch） | 67.5% | 25.0% | 80%~85% |
| BC（300 局示范 / 200 epoch） | 54.8% | 28.3% | — |
| BC + 规则 hybrid（阈值 0.4~0.8） | — | 与规则持平 | — |
| PPO（BC 预热 205k 步） | — | 16.7% | — |
| PPO（1M 步） | 见下 | 见下 | — |

> 结论：**BC/hybrid 目前与规则基线持平，尚未超过**；PPO 短程训练低于基线。M2 的 G2（BC 超过规则基线）未达成，
> 主要原因是模拟器保真度与特征仍缺关键信息（技能倍率/控制属性未进特征、J/KJ 冷却只有单一 `ar`）。
> 这是需要用真服回放继续迭代的地方，而不是流程错误。

## 4. 测试

| 命令 | 结果 |
|---|---|
| `npm run test:pk` | 观测/掩码/策略/回放/统计/大脑 6 个用例通过；JS 特征与 Python 逐位一致 |
| `npm run test:pk:ai` | 模拟器 148 武魂可跑、BC 自检（准确率 ≥0.2、回放导入）、PPO 自检（数值有限、可导出/评测） |
| `electron tools/test-pk-brain-flash.js` | 20 拍同步往返通过（hook.swf 已重编译） |

## 5. 怎么用

```powershell
python -m pk_ai.pk_sim --generate 300 --out data/pk-training/sim.jsonl --seed 5
python -m pk_ai.pk_bc --data data/pk-training/sim.jsonl --out data/pk-policy.json --epochs 150 --eval
python -m pk_ai.pk_ppo --steps 200000 --envs 8 --init data/pk-policy.json --out data/pk-policy-rl.json
python -m pk_ai.pk_sim --eval data/pk-policy.json --matches 50
```

把策略文件放到程序目录 `data/pk-policy.json`；`settings.json` 设 `pk.policyMode=bc` 或 `hybrid`。

## 6. 未完成 / 下一步

1. 用真服回放（`data/pk-replay`）混合模拟示范重训 BC；`--from-replay` 已支持。
2. 给特征补技能倍率/控制属性/独立 J、KJ 冷却（需要升特征版本并同步 JS/Python）。
3. PPO 继续训练（1M+）并调奖励/学习率；上线前必须过真服 A/B。
4. 模拟器校准：用真服回放的 DPS/命中率/时长分布对齐（`pk_ai` 里预留了接口，未实现校准脚本）。
