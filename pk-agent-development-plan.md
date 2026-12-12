# 校场 PK AI 开发计划

> 依据：`pk-agent-optimization-plan.md`（优化方案）。
> **实施状态**：M1（W1~W4）已完成于分支 `pk/261203-M1`，见 `ElectronHost/docs/pk-m1-report.md`；
> 待真服 20 局基线后进入 G1 决策门。
> 范围：单账号 PK 的"可观测、可评测、可迭代"，以及可选的上限提升（BC/RL/多账号）。
> 约定：单人开发；每项任务都给出文件位置、验收标准和估时（人日，1 人日 ≈ 6 小时有效工作）。

---

## 0. 总体节奏

| 里程碑 | 内容 | 周期 | 产出 |
|---|---|---|---|
| M1 | 观测、回放、掩码、评测、指挥自适应 | 2~3 周 | 能测出基线、能对比改动 |
| M2 | BC 策略 + 源码规则 PvP 模拟器 | 3~5 周 | 离线可训练、可评测 |
| M3 | 离线端校场协议（可选，按需） | 3~6 周 | 高保真并行评测 |
| M4 | PPO 微调（可选） | 2~4 周 | 上限提升 |
| M5 | 多账号协同、出战推荐（可选） | 3~4 周 | 组队与配置 |

**决策门**（到点必须做取舍，避免无限投入）：

- G1（M1 结束）：基线胜率、指令及时率、每局费用是否达标？不达标先调指挥与规则，不进入 BC。
- G2（M2 结束）：BC 在离线评测集上是否超过规则基线？没有则先补数据/特征，不进入 RL。
- G3（M3 结束）：模拟环境与真服动作一致率是否可接受？否则 RL 结论不可信，停在 BC。
- G4（M4 结束）：RL 在真服 A/B 是否不下降？否则保留 BC + 规则，不上线 RL。

---

## 1. 工作分解

### W1 观测与回放（P0-1、P0-2，6~8 人日）

| 任务 | 内容 | 文件 | 验收 | 估时 |
|---|---|---|---|---|
| W1-1 回放录制 | preload 累积每拍 `obs 摘要 + action + source + mask`；每 40 行或结算时经 IPC 落盘；主进程写 `data/pk-replay/<YYYYMMDD>/<matchKey>.jsonl`，结算写 `.meta.json`（双方武魂/等级/技能槽、胜负、统计、token 用量） | 新 `src/pk-replay.js`；`src/pk-agent-bridge.js`；`src/game-session-bridge.js` 新增 `action:'replay'` 分支；`src/main.js` 挂 IPC | 一局 90 秒约 900 行、<500KB；中断/异常也能落盘 | 2 |
| W1-2 回放归档与清理 | `index.jsonl` 索引；保留策略（默认 30 天或 500MB，先删最旧）；目录不可写时回退用户数据目录 | `src/pk-replay.js` | 连续写 200 局不膨胀、不阻塞主线程 | 1 |
| W1-3 回放统计工具 | 场次、胜率、平均输出/承伤、指令及时率、过期率、token、时长；按对位分组 | 新 `tools/pk-replay-stats.js` | 一条命令输出表格 + JSON | 1 |
| W1-4 确定性重放 | `createBrain` 增加可选 `seed`（可注入随机源已有）；回放按记录的动作重放，不重算 | `src/pk-brain.js`；`tools/pk-replay-stats.js --replay <file>` | 同一回放两次输出逐行一致 | 1 |
| W1-5 紧凑观测 v1 | 字段、单位、范围写成规范；新增构造器；保留原始观测给规则大脑 | 新 `docs/pk-obs-schema-v1.md`、`src/pk-obs.js`、`tools/fixtures/pk-obs-golden.json` | 体积 <400B；与旧观测在规则大脑下动作一致率 >99% | 2~3 |

### W2 动作掩码与执行安全（P0-3，3~4 人日）

| 任务 | 内容 | 文件 | 验收 | 估时 |
|---|---|---|---|---|
| W2-1 掩码规范 | 四向移动（碰撞）、J（距离/Y）、KJ（距离）、技能 1~6（CD/资源/可达/前置）；输出位图 + 原因码 | 新 `docs/pk-mask-spec.md` | 规范覆盖现有 `usable()`、`skillCanReach()`、`canStep()` 的全部条件 | 1 |
| W2-2 JS 实现 | 规则大脑与桥共用一份实现；执行器保留独立校验（纵深防御） | 新 `src/pk-mask.js`；`src/pk-brain.js` | 掩码关闭的动作在真服永不发出 | 1 |
| W2-3 Python 镜像 | 为 BC/RL 训练提供同构掩码 | `maiyatang-ai/pk_mask.py` | 与 JS 用同一份 golden 向量逐位一致 | 1 |
| W2-4 一致性测试 | 三处（JS/执行器/Python）用同一批观测校验 | 新 `tools/test-pk-mask.js` | 全量一致；失败时打印位差 | 1 |

### W3 评测与指标（P0-4，4~5 人日）

| 任务 | 内容 | 文件 | 验收 | 估时 |
|---|---|---|---|---|
| W3-1 评测 CLI | `--policy rule|bc|hybrid`、`--opponent rule|replay|sim`、`--matches N --seed S` | 新 `tools/pk-eval.js` | 一条命令出对比表（CSV+JSON） | 2 |
| W3-2 指标口径 | 胜率、场均输出/承伤、存活、技能空放率、闪避成功率、指令及时率/过期率、决策延迟、token/局 | `docs/pk-metrics.md`；`tools/pk-eval.js` | 指标定义与回放统计一致 | 1 |
| W3-3 对手回放 | 从回放提取对手动作序列作为固定对手 | `tools/pk-eval.js --opponent replay` | 同一回放对手重复评测结果稳定 | 1 |
| W3-4 基线报告 | 20 局真服规则 + 指挥，产出基线表 | `docs/pk-baseline.md` | 数值可复现（同账号、同时段） | 1 |

### W4 指挥自适应（P0-5，3~4 人日）

| 任务 | 内容 | 文件 | 验收 | 估时 |
|---|---|---|---|---|
| W4-1 配置项 | `pk.commander = { enabled, rateMode: auto|hz2|hz1|event, minIntervalMs, eventMinIntervalMs, ttlMs }`，默认 auto | `src/settings-store.js`、`src/game-preload.js` | 非法值回退默认；设置页可见 | 1 |
| W4-2 自适应频率 | 按实测 p50 选频率；连续过期/失败自动降频并记录原因 | `src/pk-agent-bridge.js` | 及时率 >80%、过期率 <10% | 1 |
| W4-3 事件触发 | 敌方开大、我方掉血 ≥15%、敌方残血、被控；受最小间隔限制 | `src/pk-brain.js`（事件已有）、`src/pk-agent-bridge.js` | 事件触发率与及时率可从回放统计 | 1 |
| W4-4 延迟实测 | 用现有 probe 测当前模型；结果写入配置默认值 | `tools/probe-pk-command.js`、`docs/pk-baseline.md` | 20 次样本，输出 p50/p90 | 1 |

### W5 BC 策略（P1-1，6~10 人日）

| 任务 | 内容 | 文件 | 验收 | 估时 |
|---|---|---|---|---|
| W5-1 PvP 特征 | 基于紧凑观测 v1 的特征函数，归一化、clip | `maiyatang-ai/pk_features.py` | 与 JS 观测同源；golden 校验 | 2 |
| W5-2 数据筛选 | 从回放选优质片段（胜场、战损比高、无空放），转训练集 | `maiyatang-ai/pk_dataset.py` | 可复现切分（训练/验证按场次） | 2 |
| W5-3 训练 | 复用 64→64→N MLP 与 BC 流程；置信度阈值 | `maiyatang-ai/pk_train.py` | 验证集动作准确率 >70% | 2 |
| W5-4 导出与推理 | 权重 JSON；JS 推理 <0.1ms；低置信回退规则 | 新 `src/pk-policy.js`、`data/pk-policy.json` | 断网可推理；无权重时规则兜底 | 2 |
| W5-5 A/B | 设置 `pk.policyMode: rule|bc|bc+rule` | `src/settings-store.js`、`src/pk-brain.js` | 真服 20 局对比不低于规则基线 | 2 |

### W6 源码规则 PvP 模拟器（P1-2C，8~12 人日）

| 任务 | 内容 | 文件 | 验收 | 估时 |
|---|---|---|---|---|
| W6-1 动力学骨架 | 位置/朝向/动作状态/硬直/浮空/技能前摇后摇 | `maiyatang-ai/pk_sim/engine.py` | 单步推进与真服回放时序对齐（抽样） | 3 |
| W6-2 命中与弹道 | 范围判定、飞行道具、打断、浮空 | `maiyatang-ai/pk_sim/combat.py` | 与回放同场景命中结果一致率 >85% | 3 |
| W6-3 技能数据 | 从 `maiyatang-knowledge.json` + 游戏配置抽 CD/范围/倍率 | `maiyatang-ai/pk_sim/skills.py` | 148 武魂可加载 | 1 |
| W6-4 Gymnasium 封装 | `reset/step`、动作掩码、奖励、固定种子 | `maiyatang-ai/pk_sim/env.py` | `check_env` 通过；32 并发跑通 | 2 |
| W6-5 保真度校准 | 用回放统计 DPS、技能命中率、平均战斗时长对齐 | `maiyatang-ai/pk_sim/calibrate.py` | 关键分布差异 <20% | 2 |

### W7 离线端校场协议（P1-2A，可选，15~30 人日）

房间创建/加入、匹配、战斗同步、结算；`loc-sj/server` 新 `compete.js`；两客户端联调；只作为评测环境，不追求全量玩法。

### W8 PPO 微调（P1-3，可选，10~20 人日）

Gym 环境 + SB3 PPO + VecEnv；奖励按优化方案 §5.3；课程（弱敌→强敌）；评测对照 BC；上线前必须过 G4。

### W9 多账号与出战（P2，可选，15~20 人日）

主进程编排（目标分配/集火/站位）；出战武魂推荐（对位胜率 + 知识库）；先 PvE 组队验证再考虑 PvP。

---

## 2. 横切任务（每个里程碑都要做）

- **打包**：新增 `src/*.js` 自动进 asar；`tools/` 不打包；`data/pk-replay` 属于运行期数据，不进安装包。
- **文档**：README「校场 PK AI」一节随功能更新；新增 `docs/pk-obs-schema-v1.md`、`docs/pk-mask-spec.md`、`docs/pk-metrics.md`。
- **Hook**：任何 `src/hook/*.as` 改动必须重编译 `hook.swf`（`src/hook/build.ps1`），JS 与 SWF 一起交付；build 会刷新 HudPanel 的编译时间。
- **配置迁移**：`settings-store` 新字段必须有默认值与非法值回退，老 `settings.json` 不需要手动改。
- **日志与隐私**：回放、日志不写账号、密码、Cookie、聊天、题目正文；token 与延迟只记数值。

---

## 3. 排期（单人，含缓冲）

| 周 | 任务 | 里程碑 |
|---|---|---|
| 第 1 周 | W1-1~W1-3 | — |
| 第 2 周 | W1-4、W1-5、W2-1~W2-3 | — |
| 第 3 周 | W2-4、W3-1~W3-3、W4-1~W4-3 | M1 |
| 第 4 周 | W3-4、W4-4、基线报告、G1 | M1 收尾 |
| 第 5~6 周 | W5-1~W5-3、W6-1~W6-2 | — |
| 第 7~8 周 | W5-4~W5-5、W6-3~W6-5，G2 | M2 |
| 第 9~12 周 | 二选一：W7（保真评测）或 W8（RL）；G3 | M3/M4 |
| 第 13~16 周 | W9（若前序达标） | M5 |

若只做 M1~M2（推荐的第一阶段），总投入约 8 周，产出：可回放、可评测、规则 + BC 双策略、模拟环境。

---

## 4. 交付物清单

| 类型 | 文件 |
|---|---|
| 运行时代码 | `src/pk-brain.js`、`src/pk-agent-bridge.js`、`src/pk-replay.js`、`src/pk-obs.js`、`src/pk-mask.js`、`src/pk-policy.js`、`src/game-session-bridge.js`、`src/settings-store.js`、`src/main.js`、`src/game-preload.js` |
| 训练代码 | `maiyatang-ai/pk_features.py`、`pk_dataset.py`、`pk_train.py`、`pk_mask.py`、`pk_sim/*` |
| 工具 | `tools/pk-replay-stats.js`、`tools/pk-eval.js`、`tools/test-pk-mask.js`、`tools/probe-pk-command.js`（已有） |
| 文档 | `pk-agent-optimization-plan.md`、`pk-agent-development-plan.md`、`pk-agent-test-plan.md`、`docs/pk-obs-schema-v1.md`、`docs/pk-mask-spec.md`、`docs/pk-metrics.md`、`docs/pk-baseline.md` |
| 配置 | `settings.json` 中 `pk.commander`、`pk.policyMode` |

---

## 5. 风险与应对（开发视角）

| 风险 | 触发条件 | 应对 |
|---|---|---|
| 回放写盘影响战斗 | 单局 >500KB 或主线程同步写 | 异步批量写、按大小滚动、写入失败不影响 PK |
| 观测改版导致行为回退 | 紧凑观测与原始观测动作不一致 | golden test 卡住合并；保留开关回退旧观测 |
| BC 学不到东西 | 优质片段太少 | 先扩大规则 bot 的录制样本，暂缓 BC，不进入 RL |
| 模拟环境失真 | 命中率/DPS 差异 >20% | 只用模拟做冷启动，评测以真服回放为准 |
| 模型延迟高 | p50 >1.5 秒 | 自动降为事件驱动；或换更快的模型 |
| Hook 改动忘记编译 SWF | 发布包行为与源码不一致 | 发布检查表强制 `build.ps1` + `test-pk-brain-flash.js` |

---

## 6. 完成定义（DoD）

- 所有新增开关默认值安全：关闭后行为与今天一致。
- 新增代码有单元测试；跨边界（Flash/JS/Python）有一致性测试。
- 回放可用于复现任意一局的决策序列。
- 真服 20 局评测报告可重复。
- 文档与 README 同步；打包产物包含新文件；`hook.swf` 与源码同版本。
