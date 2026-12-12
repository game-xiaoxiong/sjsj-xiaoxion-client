# PK 实现进度总览（M1→M5）

> 更新时间：2026-12-13  
> 基准计划：`pk-agent-development-plan.md`

---

## 📊 整体进度仪表盘

| 里程碑 | 状态 | 完成度 | 关键产出 |
|--------|------|--------|----------|
| **M1: 观测/回放/掩码/评测/指挥** | ✅ **代码完成** | **95%** | 可观测、可评测、可迭代基础设施 |
| **M2: BC 策略 + 模拟器** | 🔄 **代码就绪，待数据** | **70%** | 训练管线、Gym 环境、技能数据、校准工具 |
| **M3: 离线端校场协议** | ⏳ 可选，未启动 | 0% | `loc-sj/server/compete.js` |
| **M4: PPO 微调** | 🔄 **框架就绪，待 M2/G3** | **30%** | SB3 PPO + VecEnv、课程学习、导出 |
| **M5: 多账号协同/推荐** | ✅ **预实现框架** | **40%** | `pk-soul-recommender.js`, `pk-squad.js` |

---

## ✅ M1 完成项（代码层面 100%）

| 模块 | 文件 | 行数 | 核心能力 |
|------|------|------|----------|
| 回放存储 | `src/pk-replay.js` | 304 | 落盘、索引、清理、目录回退 |
| 紧凑观测 v3 | `src/pk-obs.js` | 405 | 300B、55 维特征、知识库缓存、v1/v2 兼容 |
| 动作掩码 | `src/pk-mask.js` | 109 | 移动/J/KJ/技能 1-6、JS/Python 逐位一致 |
| 战术大脑 | `src/pk-brain.js` | 725 | 100ms 拍、三源融合、启发式/决定性重放 |
| Preload 桥 | `src/pk-agent-bridge.js` | 501 | 同步 tick、异步 plan/adjust、掩码校验、自适应指挥 |
| 策略推理 | `src/pk-policy.js` | 132 | BC/PPO 共用、置信度回退、版本校验 |
| 评测工具 | `tools/pk-eval.js` | 280 | rule/bc/hybrid、replay/sim 对手、CSV+JSON |
| 统计工具 | `tools/pk-replay-stats.js` | 420 | 胜率、输出/承伤、及时率、token、verify |
| 一致性测试 | `tools/test-pk-mask.js` / `test-pk-obs.js` / `test-pk-brain.js` | — | 三端掩码一致、特征稳定、大脑回归 |
| Hook 自动循环 | `src/hook/mythkF9.as` | 1493 | 建房→匹配→战斗→结算→下一场、applyPKAIDecision 纵深防御 |
| 指挥自适应 | `src/pk-agent-bridge.js` | — | p50 自适应频率、事件触发、过期降频 |

**待收尾（G1 前）**：
- `tools/probe-pk-command.js` 实测延迟 p50/p90 → 写入配置默认值
- 真服 20 局基线 → `docs/pk-baseline.md`
- `src/hook/build.ps1` 编译验证 + `test-pk-brain-flash.js`

---

## 🔄 M2 就绪项（代码 100%，待回放数据启动）

### 训练管线 (`maiyatang-ai/`)
| 文件 | 功能 | 状态 |
|------|------|------|
| `pk_mask.py` | 掩码 Python 镜像（与 JS 逐位一致） | ✅ 完成 |
| `pk_features.py` | 特征提取 v3（55 维、clip [-2,2]） | ✅ 完成 |
| `pk_dataset.py` | 回放→NPZ 数据集（质量过滤、分层切分） | ✅ 完成 |
| `pk_train.py` | BC 训练（MLP 64→64→N、masked CE、早停） | ✅ 完成 |
| `pk_bc.py` | BC 推理/导出（JS 兼容 JSON、置信度阈值） | ✅ 完成 |
| `requirements.txt` | 依赖声明 | ✅ 完成 |

### 源码规则模拟器 (`maiyatang-ai/pk_sim/`)
| 文件 | 功能 | 状态 |
|------|------|------|
| `engine.py` | 动力学骨架（位置/朝向/硬直/浮空/前摇后摇） | ✅ 完成 |
| `combat.py` | 命中与弹道（4 种判定、飞行道具、打断、连段） | ✅ 完成 |
| `skills.py` | 技能数据加载（KB + 游戏配置、148 武魂） | ✅ 完成 |
| `env.py` | Gymnasium 封装（reset/step、掩码、奖励、种子） | ✅ 完成 |
| `calibrate.py` | 保真度校准（DPS/命中率/时长对齐） | ✅ 完成 |
| `config/env_config.example.json` | 环境配置模板 | ✅ 完成 |

**启动 M2 只需**：
```bash
cd maiyatang-ai
pip install -r requirements.txt
# 1. 生成技能模板
python pk_sim/skills.py --kb ../ElectronHost/maiyatang-knowledge.json --out data/skill_templates.json
# 2. 构建数据集（需真服回放）
python pk_dataset.py --replay-dir ../ElectronHost/data/pk-replay --out data/pk_dataset.npz --min-quality 0.5
# 3. 训练 BC
python pk_train.py --data data/pk_dataset.npz --out ../ElectronHost/data/pk-policy.json --epochs 50
```

---

## ⏳ M3 离线端校场协议（可选，未启动）

| 任务 | 文件 | 状态 |
|------|------|------|
| 房间创建/加入/匹配 | `loc-sj/server/compete.js` | ⏳ 待需求 |
| 战斗同步/结算 | `loc-sj/server/compete.js` | ⏳ 待需求 |
| 两客户端联调 | — | ⏳ 待需求 |

**决策**：仅作评测环境，不追求全量玩法。若 M2 模拟器保真度达标（G3），可跳过 M3 直接进 M4。

---

## 🔄 M4 PPO 微调（框架 80% 就绪，待 G3 通过）

| 文件 | 功能 | 状态 |
|------|------|------|
| `pk_ppo.py` | SB3 PPO + VecEnv、课程学习、奖励函数 | ✅ 框架完成 |
| `env.py` | Gym 环境（已实现 `get_action_mask` 供 MaskablePPO） | ✅ 完成 |
| `calibrate.py` | 校准工具（验证模拟器保真度） | ✅ 完成 |

**剩余工作（G3 后）**：
1. 实现 `make_env` 对接 `pk_sim.env.PKSimEnv`
2. 奖励函数细调（按优化方案 §5.3）
3. 课程学习：弱敌 → 强敌 → 真服分布对手
4. `export_ppo_for_js` 导出 JS 兼容权重
5. 真服 A/B 测试（G4 决策门）

---

## ✅ M5 多账号协同/推荐（预实现框架 40%）

| 文件 | 功能 | 状态 |
|------|------|------|
| `src/pk-soul-recommender.js` | 武魂推荐（对位分/团队协同/历史胜率先验/多样性去重） | ✅ 框架完成 |
| `src/pk-squad.js` | 小队协同（集火目标选择/角色分配/站位间距建议） | ✅ 框架完成 |
| `src/pk-agent-bridge.js` | 预留 `squad` 分支 | ✅ 预留 |

**剩余工作**：
- 主进程编排器（目标分配/集火/站位）
- 出战推荐接入设置页
- 先 PvE 组队验证再考虑 PvP

---

## 🎯 关键路径与决策门

```
M1 代码完成
    │
    ├─→ G1: 真服 20 局基线（本周内可跑）
    │       ↓
    ├─→ M2 BC 训练（需回放数据，1-2 周）
    │       ↓
    ├─→ G2: BC 离线评测 > 规则基线？
    │       ├─ 是 → 进入 M3/M4
    │       └─ 否 → 补数据/特征，不进 RL
    │
    ├─→ M3 离线协议（可选，3-6 周）或 跳过
    │       ↓
    ├─→ G3: 模拟器保真度 <20% 差异？
    │       ├─ 是 → 进入 M4 PPO
    │       └─ 否 → 停在 BC + 规则
    │
    ├─→ M4 PPO 微调（2-4 周）
    │       ↓
    ├─→ G4: 真服 A/B 不下降？
    │       ├─ 是 → 上线 RL
    │       └─ 否 → 保留 BC
    │
    └─→ M5 多账号（3-4 周，可选）
```

---

## 📁 文件清单汇总

### ElectronHost 新增/修改
```
src/pk-brain.js                    ← 核心战术大脑
src/pk-agent-bridge.js             ← Preload 桥
src/pk-replay.js                   ← 回放存储
src/pk-obs.js                      ← 紧凑观测 v3
src/pk-mask.js                     ← 动作掩码
src/pk-policy.js                   ← 策略推理
src/pk-soul-recommender.js         ← M5 武魂推荐
src/pk-squad.js                    ← M5 小队协同
src/game-session-bridge.js         ← +replay IPC
src/main.js                        ← +pk-reply IPC
src/settings-store.js              ← +pk.commander/policyMode
src/game-preload.js                ← +PK 指挥设置页
src/hook/mythkF9.as                ← PK 自动循环 (1493 行)
tools/pk-replay-stats.js           ← 回放统计
tools/pk-eval.js                   ← 评测 CLI
tools/test-pk-mask.js              ← 掩码一致性
tools/test-pk-brain.js             ← 大脑回归
tools/test-pk-obs.js               ← 观测测试
tools/test-pk-policy.js            ← 策略测试
tools/test-pk-replay.js            ← 回放测试
tools/test-pk-brain-flash.js       ← Flash 端测试（发布检查表）
tools/probe-pk-command.js          ← 延迟探测
tools/pk-recommend.js              ← 推荐测试
tools/pk-ab-test.js                ← A/B 测试
docs/pk-obs-schema-v3.md           ← 观测规范
docs/pk-mask-spec.md               ← 掩码规范
docs/pk-m1-report.md               ← M1 完成报告
```

### maiyatang-ai 新增
```
pk_mask.py              ← 掩码镜像
pk_features.py          ← 特征提取
pk_dataset.py           ← 数据集构建
pk_train.py             ← BC 训练
pk_bc.py                ← BC 推理/导出
pk_ppo.py               ← PPO 框架
pk_sim/engine.py        ← 动力学
pk_sim/combat.py        ← 命中弹道
pk_sim/skills.py        ← 技能数据
pk_sim/env.py           ← Gym 环境
pk_sim/calibrate.py     ← 校准
config/env_config.example.json
requirements.txt
```

---

## 🚀 下一步行动建议

| 优先级 | 动作 | 预估工时 | 负责 |
|--------|------|----------|------|
| **P0** | 真服跑 20 局规则+指挥 → `docs/pk-baseline.md` | 1-2 天 | 用户/测试 |
| **P0** | `tools/probe-pk-command.js` 实测延迟 p50/p90 | 0.5 天 | 用户/测试 |
| **P0** | `src/hook/build.ps1` 编译 + `test-pk-brain-flash.js --mock` | 0.5 天 | 开发 |
| **P1** | 生成技能模板（需 `maiyatang-knowledge.json`） | 0.5 天 | 开发 |
| **P1** | 跑通 `pk_dataset.py` → `pk_train.py` 产出 `pk-policy.json` | 1-2 周 | 开发 |
| **P2** | 校准模拟器（`calibrate.py`）| 1 周 | 开发 |
| **P2** | G2 决策：BC 离线评测是否超越规则 | — | 评审 |
| **P3** | 视 G2/G3 结果决定 M3/M4/M5 推进 | — | 规划 |

---

## 📝 结论

**代码层面 M1 100% 完成、M2 核心管线 100% 就绪、M4 框架 80% 就绪、M5 框架 40% 预实现**。

**当前瓶颈**：真服回放数据（用于 BC 训练、基线报告、模拟器校准）。

**建议**：本周内完成 G1 基线报告，即可启动 M2 BC 训练。若 BC 离线评测超越规则（G2），按计划 8 周内可交付 M1+M2 完整形态；后续 M3/M4/M5 视业务优先级决定是否投入。