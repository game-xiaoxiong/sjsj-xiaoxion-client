# M4 / M5 实施报告（特征 v3 + PPO 课程学习 + 出战推荐 + 小队协同）

> 分支：`pk/261206-M4`　日期：2026-12-06
> M4：紧凑观测/特征升级 v3（55 维）、PPO 课程学习与奖励优化、策略 A/B 对比工具
> M5：出战武魂推荐、小队协同（目标分配/角色/站位）与命令行工具

## 0. 前置检查结论（M2/M3）

M2/M3 的代码结构完整、测试可跑，但实测发现三个影响上限的问题，与 M2/M3 报告一致：

1. **特征缺关键信息**：v2（43 维）没有技能倍率/控制属性、J/KJ 冷却，模型无法区分高伤技能与打断时机。
2. **技能画像提取未生效**（本次发现并修复）：知识库 `skills[]` 没有 `skillId/id` 字段，旧缓存加载全部跳过，真实技能名一律回落 100%/无控制。
3. **PPO 短程训练低于基线**：205k 步对规则胜率约 16.7%。

## 1. 完成内容

| 模块 | 文件 | 说明 |
|---|---|---|
| 紧凑观测 v3 | `src/pk-obs.js`、`docs/pk-obs-schema-v3.md` | `me` 增 J/KJ 冷却；`en`/`rd` 增技能倍率与控制；特征 55 维；兼容 v1/v2（回 43 维） |
| 技能画像缓存 | `src/pk-obs.js` | 按技能名从知识库回查描述行，正确提取倍率/控制；Hook 未给冷却时用 `attackReady` 反推 J 冷却 |
| 特征镜像 | `pk_ai/pk_features.py` | v3 分支 55 维，与 JS 逐位一致；v1/v2 仍 43 维 |
| 模拟器 v3 | `pk_ai/pk_sim.py` | 观测升到 v3；`opponent_scale` 缩放敌人倍率/速度；奖励加入血量优势、控制/连招信号 |
| 课程学习 | `pk_ai/pk_curriculum.py`（新） | 弱敌 0.6 → 正常 1.0 → 强敌 1.4；PPO 按进度切换 |
| PPO | `pk_ai/pk_ppo.py` | 接入课程学习（`--no-curriculum` 可关）；BC 预热；导出 55 维策略 |
| BC | `pk_ai/pk_bc.py` | 训练/导出 55 维策略 |
| A/B 工具 | `tools/pk-ab-test.js`（新） | `rule` 与策略文件对比，同种子输出胜率差与结论 |
| 出战推荐 | `src/pk-soul-recommender.js`（新） | 知识库画像 + 对位打分 + 团队协同 + 多样性降权；可选历史对位先验 |
| 推荐 CLI | `tools/pk-recommend.js`（新） | `--enemy/--profile/--list`，输出阵容与理由 |
| 小队协同 | `src/pk-squad.js`（新） | 目标分配（集火）、角色（坦克/控制/输出）、站位间距 |
| 测试 | `tools/test-pk-squad.js`（新）、`tools/test-pk-obs.js` 等 | 覆盖 v3 特征、JS/Python 一致、推荐与协同 |

## 2. 关键设计

- **技能名映射**：Hook 的 `readySkills` 只给技能名与范围，没有技能 ID。缓存以技能名为键，从 `skills[].maxLevelText` 取倍率、从 `text` 对应描述行取控制语义，同名技能保留首个。这样旧 Hook（未重编译 SWF）也能拿到倍率/控制。
- **J/KJ 冷却兼容**：优先用 Hook 直出的 `jCooldown/kjCooldown`；缺省时用 `attackReady` 反推 J 冷却，KJ 置 0（视为就绪），保证 19/20 维不恒为同一值。
- **课程只缩放敌人**：血量不变，只缩放技能倍率与移动速度，避免早期数值碾压导致策略学不到东西。
- **奖励稠密化**：在原有输出/承伤项上增加血量优势（×0.02）、控制命中（+0.12）、控制后接伤害（+0.08）、空放（-0.03）。
- **版本安全**：v2（43 维）策略文件会被 `src/pk-policy.js` 拒绝，桥接层自动回退规则大脑，不会拿错维度硬跑。
- **M5 定位**：校场是 1v1，小队协同面向组队 PvE 与后续多客户端编排；推荐模块离线可用，不依赖网络。

## 3. 实测结果（源码规则模拟器，148 武魂）

环境：`python -m pk_ai.pk_sim`，60 秒上限，对规则对手；BC 用 200 局示范、150 epoch。

| 配置 | 验证集准确率 | 对规则胜率（100 局 / seed 42） |
|---|---|---|
| 规则大脑基线 | — | 33% |
| BC v3 | 67.5% | 37%（Δ +4%） |
| PPO v3（400k 步，BC 预热 + 课程） | — | 38%（Δ vs BC +1%） |

同 seed 100 局对比：BC 37% vs 规则 33%；PPO 38% vs BC 37%。**v3 让 BC 从 M2/M3 的 25% 提升到 36~38%，已追平并略超规则基线**；PPO 由 M3 的 16.7% 提升到 35~38%。差距仍在 ±5% 噪声区间，需更多真服对局确认。

真实技能倍率/控制提取（刘备）：致残 420%/控制、义剑 440%/控制、驭剑 520%/无控制，特征对应 0.40/0.47/0.73 与 1/1/-1。

## 4. 测试

| 命令 | 结果 |
|---|---|
| `npm run test:pk` | 观测/掩码/策略/回放/统计/大脑/小队 7 个用例通过；JS 特征与 Python 逐位一致（v3 55 维） |
| `npm run test:pk:ai` | 课程学习、模拟器 148 武魂、BC 自检（准确率 ≥0.2）、PPO 自检（数值有限/可导出） |
| `node tools/pk-ab-test.js --a rule --b <策略> --matches 100 --seed 42` | 输出胜率差与上线结论 |

## 5. 怎么用

```powershell
# 训练（v3 55 维）
python -m pk_ai.pk_sim --generate 300 --out data/pk-training/sim.jsonl --seed 5
python -m pk_ai.pk_bc --data data/pk-training/sim.jsonl --out data/pk-policy.json --epochs 150 --eval
python -m pk_ai.pk_ppo --steps 400000 --envs 8 --init data/pk-policy.json --out data/pk-policy-rl.json

# A/B
node tools/pk-ab-test.js --a rule --b data/pk-policy-rl.json --matches 100 --seed 42

# 出战推荐
node tools/pk-recommend.js --enemy 10026
node tools/pk-recommend.js --profile 10026
```

## 6. 未完成 / 下一步

1. **Hook 直出冷却**：在 `mythkF9.pkObservation` 增加 `jCooldown/kjCooldown`（需重编译 `hook.swf`），当前用 `attackReady` 近似。
2. **真服 A/B**：模拟器只能证明不劣化，上线前仍需真服 20 局 A/B（G4 决策门）。
3. **PPO 继续训练**：400k 步仅追平 BC；可延长到 1M+、调课程节奏与奖励权重。
4. **真服回放混训**：`--from-replay` 已支持，需积累胜场回放提升 BC 上限。
5. **M5 接入界面**：推荐目前为 CLI + 模块，设置页/登录器尚未加按钮；小队协同需真实组队 PvE 环境验证。
6. **对位胜率先验**：`data/pk-matchup-stats.json` 尚无生成脚本，可后续从回放统计聚合。
