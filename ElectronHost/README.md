# 小熊酱登录器（ElectronHost）

## 快速开始

当前版本：**V1.0.0**。发布文件只有一个：`build/小熊酱登录器-V1.0.0-Chromium87-Windows.zip`。该压缩包内包含 Windows 程序和 `resources/knowledge-base.zip` 离线知识库。

1. 将 ZIP 解压到一个有写入权限的目录；不要直接从压缩软件里运行。
2. 运行解压目录中的 `小熊酱登录器.exe`，添加或选择游戏账号并登录。
3. 如需使用 AI，在登录页右上角打开「设置」，填写兼容 OpenAI Chat Completions 的 API 地址和模型 ID。
4. 选择 API Key 来源：手动输入密钥，或选择系统环境变量并填写变量名。环境变量应在启动登录器前设置；更新变量后重启登录器。
5. 保存后打开游戏。答题会先查本地知识；只有知识库未命中且模型已配置时才请求模型。

API Key 不回传到渲染进程；手动输入的密钥使用 Electron safeStorage 或 Windows DPAPI 加密。API 地址、模型 ID 和 API Key 都可以留空，此时程序仍可使用内置规则与本地知识库。

## 知识库使用

- 发布 ZIP 中的 `resources/knowledge-base.zip` 包含 `dati-knowledge.json`（答题知识）和 `pk-knowledge.json`（PK 知识）。程序会自动读取随包知识库，无需手动解压或选择目录。
- 答题时先查当前用户的可写知识库，再查随包知识库。用户库未命中时，随包命中可以直接离线作答；两边都未命中时才调用已配置的模型。未配置模型且没有命中记录时，程序不会请求网络模型。
- 服务端确认的答题结果会学习到当前用户的可写知识库，后续可离线复用。用户库优先级高于随包数据。
- 可写知识库默认放在程序目录的 `data/vector-db`；如果安装目录不可写，自动回退到 `%APPDATA%\\小熊酱登录器\\vector-db`。设置文件保存在 `%APPDATA%\\小熊酱登录器\\settings.json`。
- 随包知识库是发布种子数据，运行时只读；用户学习记录写入可写知识库。请保留发布 ZIP 中的 `resources/knowledge-base.zip`，避免离线题库缺失。
- 开发者更新随程序发布的武魂/星魂知识时，可运行 `node tools/import-knowledge.js [源文件] [向量库目录]`。答题或躲猫猫学习到的新记录则由程序自动保存。

## 主控版设置

「设置」只提供一套通用 AI 模型配置：API 地址、模型 ID，以及 API Key 的手动输入或环境变量读取。PK、答题和副本 Agent 共用这份模型配置；不同功能的本地规则和知识库逻辑在没有模型时仍可运行。

用户知识库采用中文字符 n-gram 向量进行本地相似检索。程序随包提供答题、PK、武魂和星魂技能数据；答题正确结果和 PK 对局经验可以累积到用户目录，不会改写发布包内的只读种子库。

## 游戏会话与 Agent 接口

登录器复用游戏窗口已有的本地资源代理端口：启动时由系统分配空闲端口，监听地址固定为 `127.0.0.1`，不对局域网开放。所有游戏窗口通过各自 Electron session 的代理设置访问它；若旧游戏窗口仍缓存失效端口，Agent 请求和连接状态会回退到受控的 Electron IPC。

- `GET /www_sjsj/myt/launcher/session`：读取当前会话的 Agent 能力、启用模型基本信息和动态端口；不返回 API Key。
- `POST /www_sjsj/myt/launcher/agent/chat`：OpenAI 兼容模型调用入口。JSON 支持 `{"agent":"pk|quiz|dungeon","prompt":"..."}` 或 `messages` 数组。仅接受游戏站点 Origin；答题 Agent 还要求「AI 辅助答题」开启。服务端限制请求体、消息量、模型响应大小及并发数。
- `POST /www_sjsj/myt/launcher/knowledge/resolve` / `knowledge/learn`：游戏端按题目/提示先检索用户向量库和随包知识库；两处都未命中时才调用已配置模型；服务端正确答案回传后写入用户本地库。

Agent 类型：`pk`（PK 专家）、`quiz`（答题专家）、`dungeon`（高难副本专家），默认常开。「其他」Sheet 可单独测试煮酒和躲猫猫；诊断行显示本地命中/AI 回答/提交/判题/写库状态与题数进度。煮酒答题在提交后用服务端下发的正确选项学习；躲猫猫在服务端状态确认完成后保存提示词与服务器任务答案。

排查答题链路可查看 `%TEMP%\maiyatang_ai_daily.log`（主控收到请求、向量库命中/未命中、模型调用耗时/结果、学习写库确认）以及 `src/hook/dist/hook-log.txt`（游戏侧请求/回调和答题阶段）。日志只记题目 ID、请求 ID、来源、选项序号和错误摘要，不记录题目正文或 API Key。

## 校场 PK AI

勾选「启用AI决策」后分四层：

1. **开局对位分析（主控板 + 模型）**：进入战斗找到对手后，Hook 发送我方武魂、6 个技能槽的真实技能数据和敌方武魂 ID。主控板从知识库取双方武魂的技能描述，连同同一对位最近 3 场的胜负和统计交给模型，生成打法方案：风格（压制/均衡/风筝/反打）、站位距离、起手、连招（起手/抓硬直/收割）、远程消耗、保命技能、需要躲的敌方技能和反应方式。方案按「我方武魂+技能配置+敌方武魂」缓存；用同一方案连输两场会重新分析。模型不可用时用知识库关键词（控制、位移、攻击倍率等）生成启发式方案，不中断 PK。
2. **逐帧战术大脑（本地，`src/pk-brain.js`）**：Hook 每 100ms 同步调用 `mytPKBrainTick`，大脑按方案和实时战况（双方血量、距离、敌方当前技能及范围、硬直/浮空、飞行道具、碰撞网格）选动作：对齐 Y 轴、接近/拉开、J 普攻若干下后插技能、敌方起手后经过约 200ms 反应时间侧移或后撤、收招硬直时接连招、残血劣势转风筝、敌方残血收割。不调用模型，单次耗时小于 1ms。Hook 的 `applyPKAIDecision` 仍校验范围、冷却、碰撞。
3. **实时指挥（模型，每秒 2 次）**：对位方案由模型生成后开启。每 500ms 把游戏变量整理成约 150 token 的文字战况（相对位置、双方血蓝、敌方正在放的技能和范围、硬直/空中、可用技能、近 2 秒事件、当前意图），同时最多 1 个请求在途。模型返回接下来几秒的战术意图：`press` 压上、`kite` 按距离风筝、`bait` 引诱反打、`burst` 爆发、`retreat` 撤退，以及优先技能槽和额外要躲的技能；本地大脑把意图叠加到方案上执行。意图有效期从发出的那一帧算起，回得慢就少用一会，超过 3 秒的回答或已换场的回答直接丢弃。调用参数：max_tokens 80、单次 3 秒超时、不重试，连续失败 3 次暂停 3 秒；对位和方案放在 system 消息里、整场不变，便于服务商前缀缓存。开局方案是启发式（模型不可用）时不开实时指挥。
4. **赛后经验**：结算时把本场统计（输出、承伤、闪避次数、各技能伤害、主要承伤来源、指挥次数/丢弃/失败/token 用量）存为 PK 经验，供下次同一对位参考。没有实时指挥时（旧配置或模型不可用），每 15 秒统计一次输出和承伤，明显吃亏（承伤 > 输出×1.3）时请模型修改方案。

实时指挥每局（约 90 秒）约 180 次调用；实际延迟与费用取决于所选模型，可用 `node tools/probe-pk-command.js [次数] [间隔ms]` 以当前启用的模型实测（会真实计费）。

### 配置（`settings.json` 的 `pk` 段）

| 字段 | 默认 | 说明 |
|---|---|---|
| `pk.commander.enabled` | true | 是否启用实时指挥（模型不可用或开局方案是启发式时自动不启用） |
| `pk.commander.rateMode` | `auto` | `auto` 按实测延迟选频率：<800ms 2Hz、800~1500ms 1Hz、>1500ms 只事件触发；也可固定 `hz2`/`hz1`/`event` |
| `pk.commander.eventMinIntervalMs` | 250 | 事件触发（敌方开大、掉血 ≥15%、敌方残血、被控）的最小间隔 |
| `pk.replay.enabled` | true | 是否录制决策回放 |
| `pk.policyMode` | `rule` | 策略来源：`rule`（规则大脑）/`bc`（纯策略）/`hybrid`（低置信回退规则）；策略文件缺失或维度不符时自动回退 `rule` |

设置页暂未暴露这些选项，直接改 `settings.json` 即可；保存其他设置不会覆盖 `pk` 段。

### 策略训练与离线评测（M2/M3/M4）

Python 训练代码在 `pk_ai/`，只依赖 numpy；模拟器为源码规则蒸馏（技能范围/倍率/CD/耗蓝取自知识库），用于冷启动与离线评估，不替代真服验收。

**M4 起特征升级为 v3（55 维）**：在 v2 基础上加入 6 个技能槽的倍率与控制标识、独立 J/KJ 冷却、敌人当前技能的倍率与控制，帮助策略区分高伤技能、主动打断、管理普攻节奏。v2 训练出的 43 维策略文件会被 JS 拒绝加载并自动回退规则，需按下列命令重新训练。

```powershell
# 1) 生成示范（规则大脑自博弈；也支持用 --from-replay 导入真服回放）
python -m pk_ai.pk_sim --generate 300 --out data/pk-training/sim.jsonl --seed 5

# 2) 行为克隆，导出 data/pk-policy.json（55 维特征 v3，13 个宏动作）
python -m pk_ai.pk_bc --data data/pk-training/sim.jsonl --out data/pk-policy.json --epochs 150 --eval
python -m pk_ai.pk_bc --from-replay data/pk-replay --out data/pk-policy.json --epochs 150

# 3) PPO 微调（BC 权重预热 + 课程学习：弱敌→正常→强敌；--no-curriculum 可关闭）
python -m pk_ai.pk_ppo --steps 400000 --envs 8 --init data/pk-policy.json --out data/pk-policy-rl.json

# 4) 离线评估（对规则/脚本对手的胜率）
python -m pk_ai.pk_sim --eval data/pk-policy-rl.json --matches 50

# 5) A/B 对比两个策略（rule 表示规则大脑基线；同种子可比）
node tools/pk-ab-test.js --a rule --b data/pk-policy-rl.json --matches 100 --seed 42
```

- 把 `data/pk-policy.json`（或 `pk-policy-rl.json` 改名）放到程序目录 `data/` 下，登录器在下一次对位方案请求时下发给游戏页。
- `settings.json` 的 `pk.policyMode`：`rule`（默认）/`bc`（纯策略）/`hybrid`（置信度不足回退规则，阈值在策略文件里）。
- 回放行 `s` 字段区分 `rule`/`policy`，统计里会显示策略命中率与平均置信度。
- 特征格式见 `docs/pk-obs-schema-v3.md`；动作掩码见 `docs/pk-mask-spec.md`。
- 课程学习对手强度只缩放技能倍率与移动速度（0.6/1.0/1.4），血量不变，避免早期数值碾压。

### 出战推荐与小队协同（M5）

- 出战推荐：按知识库技能画像（控制/爆发/机动/远程/生存）做对位与团队协同打分，可选历史对位胜率先验（`data/pk-matchup-stats.json`，存在时自动使用），并对同武器/同国家做多样性降权。
  - `node tools/pk-recommend.js --enemy <武魂ID> [--pool 1001,1002] [--size 3]`：推荐阵容与理由。
  - `node tools/pk-recommend.js --profile <武魂ID>`：查看单个武魂画像。
  - `node tools/pk-recommend.js --list [--limit 20]`：浏览武魂标签。
- 小队协同（`src/pk-squad.js`，面向组队 PvE；校场 1v1 不需要）：目标分配（残血/高威胁优先集火）、角色（坦克/控制/输出）、站位间距建议。
- 相关代码：`src/pk-soul-recommender.js`、`src/pk-squad.js`；测试：`node tools/test-pk-squad.js`。

### 回放与评测

- 每 100ms 记录一行紧凑观测（约 280 字节）+ 动作 + 意图，**每局约 220KB**；结算写场次元数据（胜负、双方武魂、方案、统计、token）。
- 目录：程序目录 `data/pk-replay/<日期>/<场次>.jsonl`（程序目录不可写时回退用户数据目录 `pk-replay`）；`index.jsonl` 汇总；默认保留 30 天、最多 500MB。
- 只记录游戏状态与动作，不记录账号、密码、Cookie、聊天内容。
- 统计：`node tools/pk-replay-stats.js [--since YYYYMMDD] [--json] [--verify] [--match <key>]`
- 动作合规/分布：`node tools/pk-eval.js policy --file <某场回放.jsonl> [--json]`
- 基线表模板：`docs/pk-baseline.md`；指标口径：`docs/pk-metrics.md`。

动作掩码在每拍注入前校验，越权动作降级为等待并计数；规则见 `docs/pk-mask-spec.md`，观测格式见 `docs/pk-obs-schema-v3.md`。

窗口失焦（鼠标点到别的窗口或底部菜单）不再停止 PK：游戏会在失焦时松开所有按键并显示暂停遮罩，Hook 只重置本地按键状态并收起遮罩，下一拍重新按键。旧版登录器没有 `mytPKBrainTick` 时，Hook 自动回退到每 1.2 秒请求一次远程模型动作。

## 验证

运行 `node tools/test-settings.js`、`node tools/test-knowledge.js` 检查设置/模型代理、本地向量检索与学习；`electron tools/test-daily-automation.js` 可验证副本全选控件、底部按钮和游戏到主控板的会话连接。

答题回写的离线回归：`node tools/test-daily-agent-bridge.js`；实际 SWF11/Flash 桥接回归：`electron tools/test-quiz-flash.js`（需要本机 Flex SDK、Java 和 PPAPI）。两者均使用临时题库，不调用真实模型或消耗游戏答题次数。

PK AI 离线回归：`npm run test:pk`（观测/掩码/策略/回放/统计/大脑，含与 Python 特征、掩码的逐位比对）；`npm run test:pk:ai`（模拟器、BC、PPO 自检）。单独运行：`node tools/test-pk-brain.js`（大脑决策、preload 桥、对位分析/缓存/连败重算/启发式回退、回放批次、指挥自适应与事件触发，使用假模型服务）、`node tools/test-pk-obs.js`（紧凑观测体积/字段）、`node tools/test-pk-mask.js`（掩码与 Python 镜像一致）、`node tools/test-pk-replay.js`（回放写入/统计/清理）、`node tools/test-pk-tools.js`（统计与评测 CLI）；实际 Flash 同步调用回归：`electron tools/test-pk-brain-flash.js`。

1065 根因、协议兼容处理、Flash 性能建议与 Ruffle/AIR 替代路线见 [Flash 运行时评估](FLASH_RUNTIME.md)。修改 Hook 后必须重编译 `src/hook/dist/hook.swf`，JS 与 SWF 一起交付。
