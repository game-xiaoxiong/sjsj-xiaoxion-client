# hook/ — Flash 游戏战斗与挂机脚本目录

> 本文件为 AI 助手提供的索引说明，避免重复扫描源码。  
> 所有 `.as` 文件均为 **Flex/AS3 编译型脚本**，由 Flash 客户端加载，**不参与** Electron/Node 构建流程。

---

## 入口变更（2026-11-22）

- **所有功能改由游戏窗口底部 HTML 功能菜单点击触发**，F1~F12 / Ctrl+F1 / F10 / Shift+F10 的键盘绑定已全部移除（只保留底层按键记录给 J连段和采集示范）。
- 菜单结构：`基础`（J连/攻频/采集/帧率/AI托管/魂器捕捉/帮助，含**当前出战武魂属性**：等级+气血/内力/攻击/防御/暴击/闪避/坚韧/命中，走 `SoulAttrCalculater` 同源实时刷新）、`刷材料`（日常 / 星魂 / 天命兽 / 轮回莲台 / 城池）、`PK`。
- 魂器捕捉**不再自动选魂**：子页下拉框列出全部"魂器裂魂"武魂，必须由下拉框指定要抓的武魂；未选择时点"开始"会提示"请先选择要捕捉的武魂"。
- 武魂列表读取顺序（hook 域解析不到 `ui.godcatch.*`/`cfg.Global` 时逐级兜底）：① `GodCatchControl.getList()`（面板打开即有）→ ② 直接读 `propCatchGod` 配置（`cfg.Global.g_ResourcesManager`）→ ③ 扫描已打开捕捉面板显示列表 → ④ **协议 1129 拦截**（服务器回包里的武魂 + `g_soulKeyBox` 名字）。1129 兜底依赖 `signal.NetData.g_msgDic`（hook 域可解析），由 `_ensure1129()` 幂等包装，主动发 1128（`net.SendData`）触发服务器回包。
- 星魂子页 7 种碎片总数 = `GameData.g_orbmentList[color*1000]`（与「神将星魂」面板顶部 `NewOrbmentPageStone.refreshSepith()` 完全一致）。注意不能对 `g_orbmentList` 按 `getStoneById(id).color` 求和（含非碎片物品偏大），也不能用 `m_itemCountArr`（只含 0→正 的石头，不完整）。
- 新增 `farm/LotusTower.as`：轮回莲台自动挑战。只走游戏公开挑战入口（`ThousandTowerControl.openThousandTower` / `requestEnterLayer` / `isCurrLayer`）与正常换魂控制器（`ChangeSoulControl.tryChangeSoul`），**不改伤害、怪物 AI 或生存校验**；四备战武魂按 I→L 轮换，Boss 追踪/地面危险区优先躲避，死亡继续闯本，连续失败 10 次或到达 220 层上限停止。
- SWF 经本地代理链接 `/www_sjsj/myt/hook.swf` 提供，编译 `build.ps1` 后按文件 mtime 自动更新；可用 `node tools/verify-hook-link.js` 校验链接返回的字节与 `dist/hook.swf` 一致。

## 日常 UI 重做（2026-11-29）

- 底部菜单「刷材料 → 日常」由单按钮改为自定义面板：
  - **副本（左栏平铺 + 「更多」浮层）**：`DAILY_GROUPS` 内置在 `src/game-preload.js`，平铺只显示 4 个分组主勾选，点右侧「更多▾」弹出 `position:fixed` 浮层（挂在 `body` 上、弹在菜单条上方，不占面板高度也不被 `#menubar` 的 `overflow:hidden` 裁掉），里面是组内具体副本的细勾选：
    - `神君营副本` = 122902(动动停) + 217942(极速大作战) + 217922(勇斗树妖)
    - `日常副本` = 700003(兵贵神速) + 710003(秣马厉兵) + 730002(剑冢) + 181082(灵武秘境) + 280032(堕落树妖（简单）) + 280041(持戒修身，定期开放，每天 2 次)
    - `天命兽3副本` = 290092(天命神鹿) + 290042(天命鲮龙) + 290142(天命巨蟒)
    - `活动副本` = 日常脚本从活动渠道动态获取的副本（token `activity`），经 `DailyDungeonPlan.userIncludeActivity` 开关放行
    - 联动：点分组主勾选 → 组内细项全选/全不选；点细项 → 回写主勾选（部分选中显示半选）。执行时只收集**勾上的细项**，同值去重。
    - 290094 已从列表删除（本地资源查不到名称）。
  - **功能（右栏平铺 + 「更多」浮层）**：平铺前 5 个（城池赠心/魂力品质/技能灵炼/煮酒答题/研习心法），其余 4 个在「更多▾」浮层里，勾选状态两侧共用收集。
  - 所有项**默认全勾选**；取消勾选的分组/功能不执行，`pass`/`feat` 全不选时表示什么都不做（不再是"全不选=全部"）。opts 里的 `activity` 是活动副本开关，`DailyDungeonPlan.setUserPasses()` 把其余字符串 ID 转成 int 后过滤 `jobs()`。
  - 布局（`game-window.js` CSS）：`.dailywrap` 固定 72px = 上面左右两栏 `.dailycol`（平铺 `.dailyflat` + `.dropbtn`）+ 底部 `.dailybar`（左执行日志 `#dailylog` + 右「一键日常」按钮）。注意 `#mpane` 是横向 flex 且 wrap，`#msubpanes` 必须是 `flex-basis:100%`（占满一行宽度）+ `height:72px`，写成 `flex:0 0 72px` 会把宽度压成 72px。
  - **基础页**：新增「当前副本ID」，由 `mytState()` 的 `curpass=` 键读取 `RoomControl.stateData.roomType`，进副本后实时显示。
  - **功能（多选）**：城池赠心 + 日常任务 8 项（魂力品质/技能灵炼/煮酒答题/研习心法/卧龙塔/过关斩将/躲猫猫/领日常奖），经 `feat=` 传递；`gift` 控制 `DailyFarm.giftEnabled`，1-8 控制 `DailyTasks.enabledStates`（未勾选的 `dtTick()` 状态直接跳过）。
  - **一键日常**：`dailystart` → `daily_config` → `mytDailyStart(opts)` → `stopOtherScripts` + `toggleDaily()`，再点变「停止日常」。opts 格式 `pass=122902,700003;feat=gift,1,2`（分号键值、列表逗号）。
  - 副本「更多」浮层顶部有「一键全选 / 取消副本」，与 4 个分组主勾选和组内副本联动。
  - **执行顺序**：城池赠心（若勾选）→勾选的 8 项日常功能→勾选的固定/活动副本队列。功能阶段结束后才启动副本队列。
  - **主控板联动**：基础页当前副本 ID 前显示「主控板状态：已连接/未连接」。游戏 frame 通过动态本机代理读取会话状态，并以 `ExternalInterface` 将煮酒题目/躲猫猫提示发给主控板。
  - 煮酒答题先查程序目录下向量库；未命中时用当前启用模型辅助选择。作答后从游戏服务端回包读取正确选项，连同题目和选项写入本地库。躲猫猫也先本地检索、未命中再让模型分析；任务状态被服务端确认完成后保存提示词、类型、目标 ID 和答案记录。
  - 一级菜单「其他」新增独立「煮酒答题」「躲猫猫」测试按钮；不启动赠心或副本队列，煮酒测试目标为完整 15 题，题间等待 3 秒。
- 改动文件：`game-preload.js`、`game-menu.js`（白名单 `daily_config`）、`game-window.js`（CSS）、`Hook.as`、`DailyDungeonPlan.as`、`farm/DailyFarm.as`、`farm/DailyTasks.as`、`tools/test-menu-bar.js`、`tools/diag-menu.js`；hook.swf 已重编译。
- **遮罩结论**：「点击这里 返回神将世界哦！！」在源码层没有开关。`mythkF9.as:628-689` 原逻辑靠 TextField 文字匹配隐藏（仅神话卡脚本运行期间生效）；实测选服/主城这块提示的文字是**画死在 MovieClip 里的矢量文字**（Stage 上找不到含该文案的 TextField），因此文字扫描无法命中。已把原逻辑提炼成常驻模块 `farm/GuideOverlay.as`（对 TextField 版本仍有效），画死文字版本需从游戏资源/类名入手，当前源码未提供入口。

## 多开卡顿优化（2026-11-29，1-4 项；第 5 项"后台窗口暂停轮询"未做）

问题现象：多开时请求延迟高但带宽占用不高。根因是本地代理并发闸门被失败上报的重试占满，以及 Hook 抓包/帧率开销按窗口线性叠加。已做：

1. **上报域名直连**（`ElectronHost/src/game-window.js`）：`proxyBypassRules` 加入 `link.wanwan4399.com`、`pv.sohu.com`、`log.catearsgame.com`，这些频繁 `socket hang up` 的统计/风控请求不再占用本地代理 8 槽闸门。注意 `sjsj-client.wanwan4399.com` 仍走代理（hook 注入点）。
2. **代理快速失败 + 减少重试**（`ElectronHost/src/swf-proxy.js`）：`ESTALL` 加入 `FATAL_CONNECT_CODES`，`ATTEMPTS` 3→2、`RETRY_DELAYS` `[250,800]`→`[250]`；卡住的请求不再白占闸门约 10~30 秒。
3. **hook-log 批量异步写**（`ElectronHost/src/swf-proxy.js`）：去掉每条 POST 两次 `appendFileSync`，改为 50ms 批量 `fs.appendFile`，避免多开时同步 IO 阻塞代理主进程。
4. **协议抓包默认关闭**（`farm/NetCapture.as`、`Hook.as`）：`_netcapEnabled` 默认 false，`netcapStart()` 直接返回；需要抓包时用 JS 调 `mytNetcapToggle()` 开启/关闭（关闭时还原 `g_msgDic` wrapper）。避免热点包 hex 转换 + 独立 POST 阻塞客户端回调。
5. **帧率默认 30**（`FrameRateControl.as`）：原默认 60 会把游戏舞台从 29fps 拉到 60，多开渲染量接近翻倍；菜单仍可循环 30/60/120/180。

## 快速索引（表中 F 键为历史标识，现已全部改为菜单点击）

| 历史快捷键 | 脚本文件 | 说明 |
|--------|----------|------|
| **F1** | `farm/CampaignFarm.as` | 城池征战（10 城 + 3 种 BOSS 轮换，每 30s 扫描） |
| **F2** | `farm/TianMingFarm.as` | 天命兽（BOSS + 3 种日常本，每 30s 扫描） |
| **F3** | `farm/DailyFarm.as` | 日常本挂机（BOSS 本 + 10 种日常本 + 动态活动副本，50ms 战斗驱动；**2026-10-24 起只做刷副本，副本跑完即结束**——原日常活动状态机 `farm/DailyActivities.as` 已删除） |
| **F4** | `farm/TianMingFarm.as` | 星魂石（2 种日常本 + 天命兽，每 30s 扫描） |
| **F5** | `mythkF5.as` | 神话卡战斗（独立模块） |
| **F9** | `mythkF9.as` | 神话卡战斗（独立模块） |
| — | `farm/AIBattle.as` | AI 自动战斗（被 F3 内部调用） |
| — | `SunCeCombat.as` | **10217 神孙策** 变体战斗控制器（统一引擎 + I 蓄力，见下文） |
| — | `GuanYuCombat.as` | **统一攻击引擎**（任意武魂共用：I 就绪即放 + I 空档期 J 追打） |
| — | `src/util/JChainFilter.as` | J高速连击辅助 v3（**Ctrl+F1 开关·默认关闭**；开启后按住J清CD/跳前摇/首帧结算伤害/取消攻击位移（远程·突进技除外，防人物消失），重击段换轻击动作保留伤害（盒下标≥3全认+实测出招次序第4刀起，覆盖第4/5/6下带控制普攻；四规则：id末位/原始顿帧/盒序/出招次序观察，切武魂自动重置参照），远程后摇处理（清失手锁hasMiss+顿帧上限提至1500ms），约7~13刀/秒；**F1/F2/F3/F4运行期间自动开启**（技能空档期经虚拟按住追打J，见下节），采集/AI托管时自动暂停；新增 `setVirtualHold` 虚拟按住API） |
| — | `src/hook/JChainBridge.as` | F1-F4战斗策略↔J连段静态桥（`hold(true/false)`虚拟按住，甩技能/走门/停止前必须释放） |
| — | `BossDodge.as` | **Boss 攻击规避（启动即加载·不依赖任何脚本）**：监听服务器 Boss 出手信号（协议 36870/36866）→ 按 SkillData 命中几何预判地面危险矩形 → 危险窗口内提前走出命中框，真免伤，详见下文 |

---

## 核心模块

### 战斗核心

| 文件 | 角色 |
|------|------|
| `Hook.as` | **主入口**：F 键路由、全局开关、战斗生命周期管理 |
| `FarmFight.as` | **50ms 战斗驱动**：被 F3 调用，管理 CD/J/I 按键序列 |
| `SoulCombatRegistry.as` | **魂类注册表**：`supports()` 恒 true（2026-10-23 放开所有武魂限制）+ `create()` 按魂分流 |
| `SoulCombat.as` | 魂类策略基类接口 |
| `SunCeCombat.as` | 神孙策变体策略：统一引擎 + I 蓄力 + Boss补L + Boss规避（详见下文） |
| `GuanYuCombat.as` | 统一攻击引擎（任意武魂共用：I 就绪即放 + Boss补L + I 空档期 J 追打 + Boss规避） |
| `GuanYuSkillRules.as` | 神关羽技能规则（死代码，夹具单元测试保留） |
| ~~`GuanYuIEnhance.as`~~ | 已删除（2026-10-23 用户要求撤销无双关羽 I 频率/常驻增强；`Hook.as` 接线与探针全部移除） |
| ~~`SunCeIEnhance.as`~~ | 已删除（2026-10-23 用户要求移除神孙策 I 常驻无CD） |

### 扫描 / 寻路

| 文件 | 角色 |
|------|------|
| `DungeonScan.as` | 副本扫描核心 |
| `DungeonScanCache.as` | 扫描结果缓存（TTL） |
| `StarSoulDungeon.as` | 星魂副本 |
| `DailyDungeonPlan.as` | 日常本计划 + `BLOCKED_PASSES=[]` F3 黑名单（**2026-10-24 已清空**：此前的唯一排除项 182522 龙穴安魂已放开，代码/配置里都没有记载当初的排除原因；`isBlocked(passId)` 恒 false）；`groupDetail()` 打出共享限制组(limitGroup)构成——组上限/组已用合计/组剩余/`getAdventuneTime` 组级剩余/组内每个副本各已用次数；`quota()` 返回 `usedSelf`（本副本自己的当日消耗），带上限的副本用 `usedSelf` 而非组内合计算 `cap-used`，避免组内兄弟本先消耗把本副本挤成"剩余0"（2026-10-24） |
| `DailyCombatRules.as` | 日常本战斗规则；`targetRejectReason()` / `campRejectReason()` 按 `targetAllowed` 的原判定顺序给出拒绝原因（不改筛选结果），供无目标诊断使用 |
| `DailyCombatControl.as` | 日常本战斗控制 |
| `DailySettlement.as` | 日常结算 |

### 支撑模块

| 文件 | 角色 |
|------|------|
| `BattleTargets.as` | 战斗目标选择；`noTargetReason()` 无目标诊断 dump（阵营表原始内容 + 拒绝原因计数 + 全局怪物表快照） |
| `BossDodge.as` | **Boss 攻击规避**（启动即加载，2026-10-24；取代实测无效的 MonsterQuiesce）：静态信号层装 `SkillActOtherRoleControl.monsterPrepareSkill`（协议36870）/`monsterCaseSkill`（36866）两处实例方法补丁，按 `MonsterInfo.bossType==1` 过滤只记真 Boss，用 `SkillData` 命中几何（hitTestMethod 1=矩形 `testSkillCube` / 2=圆形 `testSkillCircle`）算地面危险框入共享威胁表；实例逃逸层 `escapeTarget(now,me)` 在窗口内返回最近无墙边的逃逸点（超出边距 64px），超时放弃+冷却；状态串"规避Boss攻击"，日志前缀 `[Boss规避]` |
| `FlyingTrapDodge.as` | **整屏飞行陷阱逃逸**（F1-F4 共用，2026-10-23）：只躲"在飞(speedX/speedY≠0)且判定带跨度≥0.8屏宽(768px)/高(432px)"的敌方击倒弹；逃逸超时记放弃名单+冷却，状态串"躲避陷阱/飞行道具"，日志前缀 `[陷阱逃逸]`；站桩挪位整套已删除 |
| `FrameRateControl.as` | 帧率控制（避免检测） |
| `HeartProtocolObserver.as` | 心跳协议观测 |
| `LocalBattleLink.as` | 本地战斗链接 |
| `farm/BootLoader.as` | 引导加载器 |
| `farm/HudPanel.as` | 悬浮面板 UI |
| `farm/ManualCapture.as` | 手动截屏 |
| `farm/ProtoBridge.as` | 协议桥 |
| `farm/Support.as` | 公共支撑 |
| `farm/FriendshipTree.as` | 友谊树 |

---

## SoulCombatRegistry — 魂类注册

```actionscript
// SoulCombatRegistry.as（2026-10-23 放开所有武魂限制）
supports(soulID) 恒返回 true
create(soulID, resolve, log) = soulID==10217 ? new SunCeCombat : new GuanYuCombat
```

- **任意出战武魂**都执行统一攻击逻辑（I 就绪即按 I，空档期追着锁定目标高频 J）；神孙策在此基础上仅多"前3次 I 蓄力"。

---

## Boss 攻击规避（`BossDodge`）— 启动即加载（2026-10-24 用户要求）

**取代上一版方案**：`MonsterQuiesce`（怪物静默，2026-10-23）用户实测无作用——它的失效诊断日志恰好预测了这一点（见其"服务器仍在结算怪物攻击"条），说明**服务器有独立怪物 AI**，堵客户端出手上报没用。已整套删除。

本方案改走**服务器驱动的 Boss 出手信号**：在命中窗口到达前把玩家挪出命中框。

### 为什么可行（sj-source 反编译结论）

伤害由服务器结算（`AttackControl.as:178-194` 直接写服务器给的 `finalHP`），但**玩家位置是客户端上报的**（`Send.sendSkillCMD` 带 `me.x/me.y`），服务器按自己看到的坐标判命中 —— 所以**提前走出命中框能真免伤**。游戏没有预警圈（`BuffDamageFloor.as:18-21` 只是命中后 `actID=12`），因此必须靠服务器信号预判。

### 信号链（服务器 → 客户端）

| 环节 | 位置 |
|------|------|
| 协议注册 | `fight/CallbackReceiver.as:91-92`：36870 `monsterAttackPrepare`、36866 `monsterAttackPlayer` |
| 出手预告（**最早**） | `SkillActOtherRoleControl.monsterPrepareSkill`（:97）——在 `hitDelay` 命中之前到达，自带服务器坐标与朝向 |
| 命中补记 | `monsterCaseSkill`（:155） |
| Boss 分支 | `MonsterInfo.monType` 1/2 → `SkillData.castByServer=true` → `BigBossControl.playBossSkill`（:189），**不写怪物 `curSkillID`** → 必须打实例方法补丁（改类静态方法无作用） |

### 危险几何与命中判定同源

`skillHitTest`（:386）按 `hitTestMethod` 分发：1→`HitTestMath.testSkillCube`（:257）矩形、2→`testSkillCircle`（:250）圆形、0→无框。BossDodge 用同一套公式算地面危险框：

- 矩形：origin=`(caster.x + x*dir, caster.y - y)`，框=`[origin.x, origin.x+rangeX*dir] × [origin.y, origin.y-rangeY]`；
- 圆形：中心=`(caster.x + rangeX*dir, caster.y - rangeY)`，半径 `rangeR`；
- 加 `MARGIN=34px` 边距，逃逸点取最近且不被墙挡的边、超出 `ESCAPE_OUT=64px`。

### 窗口构成

`prepareTime + hitDelay + 前导 300ms(LEAD_MS) + 尾随 250ms(WINDOW_TAIL_MS)`。超过 `TIMEOUT_MS=2000ms` 仍逃不出去 → 记放弃名单 + `COOLDOWN_MS=3000ms` 冷却。

### 口径与天花板

- **只躲真 Boss**：`MonsterInfo.bossType==1`（口径同 `BattleTargets.nearestBoss`）；普通怪、精英(bossType=2)、场景物件(bossType=3)、异房间一律不记。
- **不重复处理弹道类 Boss 技能**（纯弹道/无地面框）：由 `FlyingTrapDodge` 覆盖。
- **天花板**：瞬发贴身技能（`prepareTime=0` 且无地面框）没有可用窗口，无法规避。

### 分层与安装时机

- **静态信号层**（进程唯一）：`install(def,log)` 打两处实例方法补丁，威胁入共享表 `s_threats`；`uninstall()` 还原原方法并清空威胁表。
- **实例逃逸层**（每战斗策略一份）：`escapeTarget(now,me)` / `reset()` / `suspend()` / `dodges`——超时、放弃名单、冷却各自独立。
- 本 Hook 是宿主，游戏本体由 `boot()` → `BootLoader.as:36` 异步载入当前 `ApplicationDomain`，所以 `onAdded` 时类定义还不存在：`tickJChain()`（40ms 常驻）里调 `BossDodge.install(def, logLine)` 重试，装成功后每次调用直接返回 true（幂等）。

### 诊断

- `[Boss规避] 已启用（协议36870/36866 → SkillData 命中几何预判）`：补丁生效。
- `[Boss规避] 进入逃逸 ...` / `[Boss规避] 逃逸超时放弃 ...`。
- `[Boss规避] 已恢复原方法`：`uninstall()` 完成。
- 状态串：`规避Boss攻击`。

### 已知边界

- **伤害由服务器结算**（`AttackControl.as:178-194` 直接写入服务器给的 `finalHP`），本模块只能阻止出手上报，无法撤销已结算的伤害。
- 游戏**没有"预警圈"可提前躲**：`BuffDamageFloor.as:18` 只是命中后把 `actID` 强制成 12。
- 与挂机脚本互不依赖：怪物仍会移动、仍可被我方技能命中（我→怪的伤害走客户端命中检测+上报，与怪物是否出手无关）。

---

## F1-F4 统一攻击逻辑（2026-10-23 用户口径）

四个挂机脚本运行期间各自自动开启 Ctrl+F1 的 J 连段能力，并由战斗策略（`GuanYuCombat` 主引擎 / `SunCeCombat` 神孙策变体）驱动统一攻击流程。

### 统一流程（两策略一致）

```
held状态机(蓄力/SunCe按键验证) → Boss地面危险区逃逸(BossDodge) → 整屏陷阱逃逸(FlyingTrapDodge) →
I就绪(target门控) → Boss补L(保护窗门控) →
传送门(serverPortal匹配||无目标，立即走，不等I CD) → 无目标等待 → J阶段(hold+approach/goTo)
```

- **I 就绪即按 I**：CD=0、蓝够且有屏内目标立即按 `gAttack_2Code`；空房不甩 I（不把领域丢在空房间）。
- **I 空档期高频 J**：`JChainBridge.hold(true)` 追着锁定/最近目标高频 J 连击（60-140ms/刀），**无距离门槛**；被障碍物挡住同样用 J（`blockedOnRoute` 优先锁定挡路者）；Boss 优先锁 `MonBossType=1` 的最近 Boss。
- **出手保护窗 `J_CAST_SUPPRESS_MS=900ms`**：I 出手后 900ms 内不按 J——连发的 J 按键会 `killSkillAct` 顶掉技能动作，也会清掉 `curSkillID` 的 CD/读条。L 与 I 共用这一套门控（刚按完技能的 900ms 内不按别的技能键）。
- **Boss 补放 L（2026-10-24 用户口径，所有武魂）**：选中目标是真 Boss（`MonBossType=1`）且 I 不可用（CD中/蓝不够/不可按键）时按 `gAttack_4Code`（默认 keyCode **76 = L**）。I 优先（主伤害技能）；U 仍不出现。就绪口径抽到 `DailyCombatRules.readySkillByCode(control,gd,me,key)`，两策略共用。
- **Boss 规避（2026-10-24）**：危险窗口内优先沿 `BossDodge.escapeTarget()` 走位，状态串"规避Boss攻击"，本拍不甩技能。
- 每拍先 `hold(false)`，所有提前返回分支保持释放，只有 J 阶段重新 `hold(true)`；`reset()/suspend()` 一律 `clear()`。

### J连段自动开（F1/F2/F3/F4 一致）

| 环节 | 实现 |
|------|------|
| **自动开启** | F1=`_zcJChainAuto`（`toggleCampaign`）、F2/F4=`_tmJChainAuto`（`toggleTM`）、F3=`_jChainAuto`（`toggleDaily`）：启动时若 J连段未开则自动 `toggleEnabled()` |
| **恢复原状** | `zcStop`/`tmStop`/`dailyStop` 及内联停止分支：`if (_xxxJChainAuto && _jChain && _jChain.isEnabled) _jChain.toggleEnabled()`（仅我们开的才关）+ `JChainBridge.clear()` 兜底 |
| **暂停放行** | `Hook.jChainPaused()` 只剩 采集/PK/AI托管——F1/F2/F3/F4 运行均不再暂停 J连段 |
| **虚拟按住** | `JChainFilter.setVirtualHold(on)`：等同玩家物理按住攻击键（不写 `_phys`，物理键手感不受影响） |
| **静态桥** | `JChainBridge.hold(on)` / `clear()` / `holding`：战斗策略经它驱动 J连段（Hook 启动时注入 `filter`），状态变化才写 filter |
| **后台照常** | 窗口挂后台（未选中）时挂机仍照打：`contextAllows(allowInBg)` 对**虚拟按住**放宽"窗口激活"——`staticCFG.isStageActivate` 只由窗口焦点驱动（`StateGamePlay.onStageFoucsInActive` 置 false），**并非游戏按键闸门**（`KeyControl.doKeyDown` / `keyDownToCastSkill` 都不查它），旧版会把它当门挡住 J（2026-10-24 用户实测：窗口挂后台后不再用 J 普通攻击）。**物理按住仍受该门约束**：失焦后玩家其实早已松手，而 Flash 不会为失焦期间松开的键派发 KEY_UP，`_phys` 可能残留 → `Hook.dailyDeactivate` 另调 `_jChain.clearPhysical()` 清掉物理按住记录，重新聚焦不会无限连发。大厅（`isCommonArea`）与聊天输入焦点对两条路径都仍生效 |
| **Boss优先** | `BattleTargets.nearestBoss(targets)`：视野内有 `MonBossType=1` 的 Boss 时两策略都锁定最近 Boss，I 与 J 追打都围着它打 |

### 陷阱逃逸规则（`FlyingTrapDodge`，F1-F4 共用）

- 只躲**同时满足**两个口径的敌方击倒弹（`hurtAction ∈ {8,9,12}`）：①**在飞**（`speedX/speedY ≠ 0`）；②**整屏体量**（判定带跨度 `|rangeX|` 或 `|rangeY|`（圆形按 `rangeR*2`）≥ 0.8 屏宽 768px / 屏高 432px）。
- 原地落点/静态陷阱、小型弹一律**不躲**；站桩挪位（`STANDSTILL_MS/STEP_MS/STEP_FAIL_MAX/_sawTrap/_step*`）已整套删除。
- 危险矩形并入 180ms 剩余弹道预判 + 34px 边距；逃逸点取最近且不被墙挡的边；1500ms 逃不出去记入放弃名单（本图内不再尝试）+ 3000ms 冷却，打 `[陷阱逃逸] 逃逸超时放弃` 日志。
- GuanYu 用 `goTo` 走位、SunCe 用 `moveToPortal` 走位；I-cast 前先闪避，状态串"躲避陷阱/飞行道具"。

### Boss 攻击规避规则（`BossDodge`，2026-10-24）

- 只躲**真 Boss**（`MonsterInfo.bossType==1`）的**地面判定**技能：信号来自协议 36870 `monsterAttackPrepare` / 36866 `monsterAttackPlayer`，经 `SkillActOtherRoleControl` 的两处实例方法补丁记录。
- 危险框与游戏命中判定同源（`skillHitTest` → `testSkillCube` / `testSkillCircle`）：矩形 `hitTestMethod=1` 用 `rangeX/rangeY`，圆形 `hitTestMethod=2` 用 `rangeR`，`hitTestMethod=0` 或范围全 0（纯弹道）不记。
- 窗口 = `prepareTime + hitDelay + 300ms 前导 + 250ms 尾随`；框内玩家沿最近无墙边逃逸（超出 64px，边距 34px）。
- 1500→2000ms 逃不出去记放弃名单 + 3000ms 冷却，打 `[Boss规避] 逃逸超时放弃`。
- 优先级：Boss 逃逸 > 整屏陷阱逃逸 > I 就绪 > Boss补L > 传送门 > J 追打。
- **天花板**：瞬发贴身技能（`prepareTime=0` 且无地面框）没有可用窗口；纯弹道 Boss 技能由 `FlyingTrapDodge` 覆盖，不重复处理。
- 玩家坐标客户端上报，故提前走位能真免伤（详见上文《Boss 攻击规避》）。

### 诊断日志（2026-10-24，用户实测"怪在屏里但站着原地不动"、"动态活动副本只打一个"后加的）

- **`[目标诊断]`**（GuanYu/SunCe 的"无目标"分支，每 3 秒最多一条）：打出 `me.social`、阵营表内敌方/中立条目数、每条 `targetAllowed` 的**拒绝原因计数**（`通过` / `屏外(xRange/yRange<0)` / `已死亡` / `无HP或HP<=0` / `不同地图` / `social=0(中立怪)` / `与己方同阵营` …）、首个被拒目标的 id/classID/social/HP/x/y/xRange/yRange/mapID，以及全局怪物表快照（同图数、屏内且存活数、样本）。
  - 三条判读路径：`阵营表为空` → 怪没 `addRole` 进阵营表（副本传送时可能漏注册）；`全部被排除{原因=N}` → 阵营表有怪但被某个过滤条件挡掉；`通过=N` → 目标其实在，问题出在 `nearest`/传送门优先级。
  - `全局怪物表 同图=N（其中未标地图=M）`：`mapID=0` 的条目是**没标地图的残留**（尸体/场景物件），不一定是本图怪物——2026-10-24 的 700003 卡死局里"同图=2 屏内存活=2"实际全是 `mapID=0` 的 `classID=303220 social=1`（social 与玩家同阵营，压根进不了敌方/中立阵营表）。
- **`[走路诊断]`**（`GuanYuCombat.goTo` 在"卡住换轴"时，紧跟 `[关羽走路]` 一条）：打出角色 `位置(x,y)`、`目标(x,y)`、四个移动键码（`gMoveUp/Down/Left/RightCode`）、`我按住{...}`（本次实际按下的键）、`getDir()`（游戏读到的方向位掩码）、`buff拦键{右,下}`（`buffContainer.blockKeyDown`）、`前方格/后方格{X,Y}`（`checkCanMove` 通行性）。
  - 判读：`我按住` 全 0 → 按键码是 0 或 `doKeyDown` 被吞（`KeyControl` 里 emoji 模式、新手引导 autoWalk、buff 拦键都会静默 return）；`我按住` 有 1 但 `getDir` 为 0 → 游戏没读到方向；`前方格`/`后方格` 全 0 → 真楔死在障碍间。
- **`[F3副本心跳]`** 现在带 `位置=(x,y)`，可逐拍核对角色有没有在动。
- **走路脱困三档候选**（`GuanYuCombat.goTo`，2026-10-24 用户实测"站着不动只普工"后加）：目标 597px 外、`[关羽走路] 卡住换轴` 连发三次的场景。候选顺序是 **当前轴正方向 → 另一轴正方向 → 沿目标相反方向退一步**；三档全被挡才回落按住首选方向顶墙（并打诊断）。原来两轴都被挡时仍死按被挡方向，永远出不来。

### J 追打距离门槛（2026-10-24，"站着不动只普工"的真正根因）

- **根因（用户点破、源码验证）**：`KeyMoveMeControl.key4DirectionMovePlayer` 里
  ```as
  if(_loc2_.curSkillID != 0)
  {
      _loc4_ = RolePlayerControl.getInstance().getPlayer(GameData.me.id) as Player;
      if(!(_loc4_ && _loc4_.checkdRunFrame())) return;   // ← 移动按键被静默吞掉
      _loc3_ = 3;
  }
  ```
  而 `Player.checkdRunFrame()` 是 `m_body.currentFrame >= m_body.data.m_dRun - 1` —— 只有**出招动画的尾部几帧**才放行移动。J 高频连段（60-140ms/刀）让 `curSkillID` 几乎永远非 0，可走窗口极小 → **角色原地只普工，永远走不动**。这解释了为什么 J 和 I 都正常出招、唯独走位失灵。
- **改法**（`GuanYuCombat` + `SunCeCombat` 同口径）：目标在 J 攻击半径外 → **松开 J 专心赶路**（`curSkillID` 归 0，移动放行）；进入半径内 → 才开 J 连段。状态串据此变成 `赶路目标=… 距离=597/半径=… 赶路中(J已松开)` / `J连段追打 目标=… 距离=…/半径=… J高频连击中`。
- **半径来源**：`SkillMeActControl.getSkillArrByKeyCode(gAttack_Code)` → `GameData.g_skillAll.getSkill()` 的 `rangeR`（圆形判定）与 `rangeX`（矩形判定）取较大者。**读不到时兜底 2000**（= 退回旧的无门槛行为），而不是编一个可能过小的数值把角色困在远处空摆——宁可退旧行为，也不引入新的走不动。
- **保留的原行为**：被障碍物挡住时 `nearest()` 会把挡路者本身当目标（距离很近）→ 仍在半径内 → 照样用 J 砸它。
- 测试：`testJMeleeGate()` 6 条用例覆盖出半径松开/入半径开打/矩形 rangeX/读不到兜底/半径内挡路者仍砸。
  - 实现：`BattleTargets.noTargetReason()`（只读，不改筛选结果）+ `DailyCombatRules.targetRejectReason()` / `campRejectReason()`（判定顺序与 `targetAllowed` 完全一致，不新增筛选条件）。
- **`[F3共享组诊断]`**（`dailyChooseDungeon` 在 `remaining<=0` 且 `limitGroup>0` 时，每个副本只打一次）：打出共享限制组构成——`组上限` / `组已用合计` / `组剩余` / `getAdventuneTime(组级剩余)` / `组内副本各已用{passId=次数,...}`。
  - 判读：组内多个动态活动副本**共用一个剩余次数池**（`RoomControl.getAdventuneTime` 返回组级剩余）。若组池还没打空却出现"只会打一个"，先看下方《F3 轮转选本》。
  - `[F3副本计划]` 同时给每个 job 标了来源（`fixed` / `activity`），可核对动态发现到底找到了几个副本。

### F3 选本顺序（2026-10-24：先改轮转，后恢复顺序）

- **最终行为 = 顺序刷本**：`D_VERIFY` 成功后 `!limited || id==700003 || remaining==0` 才前进游标，游标不绕回，整队列走完即结束。同一本刷到本流程预算用尽才换下一本。
- **曾改轮转、已撤回（同日）**：一度把 `D_VERIFY` 改成"无条件游标 +1"（每本各刷一次再绕回起点），理由是共享限制组下同组动态副本共用剩余次数池、贪心重复会把整池打空。**实测证伪**：`hook-log-50469.txt` 显示本队列 10 个副本各占**独立**共享组（31/32/33/165/133/51/52/53/294/295），不存在同组兄弟本，共享池问题不适用。轮转唯一的效果是把 `290042`（天命鲮龙）从序列第 13 个本提前到第 6 个本，角色累计消耗更大、更容易死在那一本——日志里 4 次 `角色死亡：290042` 的分项**恒为** `{280032=1,730002=1,710003=1,700003=1,181082=1}`（前 5 本各 1 次即停），正是"每个本只打一次"的表象。
- **额度逻辑本身没坏**：同一份构建里 `1999.5s [F3结束] 全部副本完成；完成副本=26；分项={280032=2,730002=3,710003=4,181082=2,182512=3,182522=2,290042=3,700003=1,290092=3,290142=3}` —— 每本打满次数、700003 恰 1 次，即期望行为。
- **`usedSelf` 上限修正**（`DailyDungeonPlan.quota`）：带上限的固定本（`limit()` 非 0，如 700003/710003/730002）若在共享组里，原来用**组内合计** `used` 去算 `cap-used`，组内兄弟本先消耗会让上限提前归零、把本副本挤成"剩余 0"。现在 `remaining()` 改用**本副本自己的** `usedSelf`；组池本身仍由 `serverRemaining` 约束，不会被绕过。此项保留。
- **顺带修掉的两个整轮终止**（保留）：`次数未同步或已跨日` 原来是 `throw`（被外层 catch 打停整个 F3），现在改为**跳过该副本继续下一本**；`结算后服务器次数未减少` 原来是 `dailyStop`，现在标记该副本预算耗尽并跳到下一本。
- **剩余风险（未修）**：`290042`/`290142` 的战斗难度本身会致死，顺序刷只是延后遇到；另有武魂 10314 连续 9 次 `未收到通关结果就离开副本`（`完成副本=0`，`阵营表为空` + 怪物全 `mapID=0 social=1` 残留），是另一条独立问题。

### F3 黑名单清空（2026-10-24）

- **`BLOCKED_PASSES` 已从 `[182522]` 改为 `[]`**（`DailyDungeonPlan.as:14`），`isBlocked()` 恒 false，可见的活动副本全部进计划。
- 原先唯一的排除项是 **182522（龙穴安魂）**。它在 2026-10-23 的 `ce742df 优化脚本` 里随"放开副本限制"一起引入（同时删掉了神孙策跳过 280032 的旧规则），**但代码注释、README、git log 里都没有记载排除原因**；`git grep` 全仓库只有它自己和我们这两行引用。
- 从数据看它没有特殊性：和 `182512`（引火通脉）同属活动渠道 `channel=4` 的普通活动本（见《F3刷图问题与复盘说明.md》6.1 节，二者被并列为"不按名称匹配"的例子），走统一武魂战斗策略即可。
- 若放开后它跑统一策略会卡住，把它填回 `BLOCKED_PASSES` 即可，一行改动。

### F3 每天一次的副本（2026-10-24，修复"700003 被打完次数"）

- **根因（日志实测，`hook-log-50469.txt`）**：`getPassComCount(700003)` **恒为 0**。服务器把共享限制组 31 的次数全部记在组内**另一个副本**头上——打完一轮 700003 后日志是
  `[F3共享组诊断] 700003 组上限=4 组已用合计=4 组内副本各已用{700001=0,700002=4,700003=0,700004=0,700005=0,700006=0,700007=0}`
  所以"700003 只打一次"那道判断（`used==0 && serverRemaining>0`）读到的是死值，跨 F3 重启永远为真。实测 11:14 那轮卡死在 700003 没打通，11:42 那轮开始时组 31 已用已从 2 变 3 —— **卡死那轮白烧了 1 次**。次数是在**进本那一刻**扣的、失败不返还，所以必须一次只进一次。
- **改法**：`DailyDungeonPlan` 加 `PER_DAY_ONCE = [700003]` + `doneToday/markDoneToday/releaseToday`（记录在 SWF 静态成员里，整局游戏一个 SWF 实例，F3 重启、账号切换都保留；只有游戏页面重载或程序重启会清空）。`remaining()` 先判 `doneToday` 再判服务器计数；`DailyFarm` 在**进入战斗那一刻** `markDailyOnce()`（次数此时已扣），进本超时且从未进入战斗时 `releaseDailyOnce()` 放行；`dailyChooseDungeon()` 里对每天一次的副本单独打"[F3副本跳过] … 今日已进过一次（每天一次，组内次数已扣且失败不返还，不再重试）"。
- **`[F3副本次数]` 日志新增两个字段**：`组已用合计=`（组内合计）与 `本本计数=`（`usedSelf`，恒 0 那种本一眼就能看出来），以及每天一次的副本追加 `每天一次(今日已进/今日未进)`。
- 需要给别的本也限定每天一次，往 `PER_DAY_ONCE` 里加 passId 即可。

### FPS 浮层：可拖拽 / 可隐藏（2026-10-24）

- **原来没有任何办法去掉它**：`FrameRateControl` 里只有 F10 切帧率，浮层写死挂在 stage 上、`mouseEnabled=false` 纯展示，既不能拖也不能藏，一直盖着游戏左上角 UI。
- **现加两个办法**：
  - **Shift+F10** 显示/隐藏。隐藏后从 stage 摘掉，`showRate()` 直接 return，不再重画也不再挂回。
  - **直接拖拽**：浮层 `mouseEnabled` 改为 `true`，按住本体拖动，位置在本次游戏会话内保留。代价是那块约 220×20 的区域会挡住下面的点击，所以配了隐藏和拖拽——不用时直接藏掉或拖到空白处。
  - 按下浮层时 `preventDefault` 挡掉这一击，避免拖拽起点上的游戏按钮被误触；窗口失焦时中止拖拽并移除 stage 上的 MOVE/UP 监听（Flash 不会为失焦期间松开的事件派发 KEY_UP/UP，监听会残留）。
- 日志：`[F10帧率] 浮层显示=开/关（Shift+F10 切换，浮层可直接拖拽移动）`。
- 遗留：`farm/HudPanel.as` 的 HELP_LINES 里"F10 帧率切换"那条（用户自改文件，未动）可以顺手补一句 Shift+F10，需要就说。

### 帧率浮层不再抢 display list（2026-10-24，用户反馈"打开兑换数量弹框偶尔卡住"）

- **改动**：`FrameRateControl.showRate()` 原来"不是 stage 最上层就 `addChild` 把自己挪上去"，每秒执行一次。游戏打开兑换/确认弹框时把它设为最上层，下一拍就被我们压回上层，两边互相抢，每次 `addChild` 还触发子树 `FULL_CHANGED` 重排。现改为**只在被场景重置摘掉时重新挂回**，不抢顶端。FPS 文字偶尔被游戏 UI 盖住是纯视觉代价；要彻底避开用上方那节的 Shift+F10 隐藏或拖拽。
- **新增停顿探测**：单帧间隔 >= 300ms 打一条 `[帧率] 单帧停顿 Nms；stage最上层=类名:名称`（5 秒限频）。下次再卡能直接看出当时最上层是游戏弹框还是我们自己的浮层。
- **排查结论（诚实）**：用户给的那张截图里**脚本没在跑**——顶部只有 `FPS 60.0/60 武魂=10501 副本=—`，没有蓝色"F3 刷日常本"状态条，`副本=—` 表示不在任何房间。脚本未运行时期望的钩子几乎全停：`JChainFilter.tick()` 在 Ctrl+F1 关闭时直接 return、`tickJChain` 只剩幂等的 `BossDodge.install()`、`hudUpdate` 未被调用、日志 POST 基本停止。没找到能解释该现象的、只在我们这边活跃的活跃源，因此更可能是游戏侧 Flash 弹框自身的绘制/焦点问题。
- **遗留**：`farm/HudPanel.as` 的 `hudUpdate()`（用户自改文件，未动）也有同样的"不是最上层就 `addChild`"写法，脚本运行期间每 500ms 一次，同样会与游戏弹框抢顶端。需要同样处理时按本节第 1 条改法改那一处。

### 状态串

- GuanYu：`J连段追打 目标=… J高频连击中` / `追进目标=… 追进中`；SunCe：`追打目标=… J连段中 CD(ms)=… I累计=…`；I 就绪即按：`I就绪即放 技能=…`；选中 Boss 补放：`Boss补放L 技能=…`（两策略同串）；走位：`规避Boss攻击` / `躲避陷阱/飞行道具`。
- 自动开启日志：`[F1城池] ... J连段已随F1自动开启` 等；`[J连段] 已开启（Ctrl+F1）` 为开关时的同一条日志。

---

## SunCeCombat — 神孙策 (10217) 策略

### 战斗流程

```
held状态机(蓄力/吞键验证) → Boss地面危险区逃逸 → 整屏陷阱逃逸 → I就绪(组CD=0、蓝够、有屏内目标) →
Boss补L(选中真Boss、I不可用、过了保护窗) →
传送门(serverPortal匹配||无目标，立即走) → 无目标等待 → I空档期J追打(hold+approach)
```

### 关键机制

| 机制 | 说明 |
|------|------|
| **I 蓄力** | 前 3 次 I 施放按住 3 秒蓄力（`CHARGE_THRESHOLD=3`），之后瞬发；被游戏吞键（`VERIFY_MS=80` 后 `coolTime` 仍为 0）立即松开重按，蓄力计数回退 |
| **I 自然 CD** | `CLEAR_CD=false`：`getIState` 不清零 I 组 `coolTime`，按自然客户端 CD 走（唯一拦截点 `isSkillAlowToCast`，`SkillMeActControl.as:841`）。如需恢复无CD，把常量改 `true` 重编译 |
| **I 目标门控** | 与统一逻辑一致：空房不甩 I，有屏内目标才释放 |
| **传送门不等 I CD** | 2026-10-23：服务器推开的门或无目标时立即走门，不再有"等CD传送"分支 |
| **J 追打** | I 空档期（CD中/蓝量不足）`hold(true)` 追着锁定目标高频 J；蓄力期间不移动、不走门、不用 J 打断 |
| **Boss 补放 L** | 选中真 Boss 且 I 不可用时按 `gAttack_4Code`（默认 keyCode 76）。**不计入 `_iCastCount`**（那决定"前3次 I 蓄力"，只对 I），故单独走 `castL`：借用同一套按住/松手状态机与 900ms 保护窗，`_verifyCharge=false` 保证吞键不回退 I 计数 |
| **Boss 规避** | `_bossDodge.escapeTarget(now,me)` 优先于整屏陷阱逃逸：危险窗口内沿最近无墙边走出命中框，本拍不甩技能，状态串"规避Boss攻击" |

### I 技能常驻增强（已全部撤销）

> **三项 I 改动均已撤销（2026-10-23 用户要求）**：
> 1. **神孙策常驻无CD**：`SunCeIEnhance.as` 及其 `Hook.as` 接线已删除。
> 2. **神孙策 F3 无CD**：`SunCeCombat.CLEAR_CD` 改回 `false`，F3 走自然 CD。
> 3. **无双关羽 I 常驻增强**：`GuanYuIEnhance.as` 连同 `Hook.as` 三处接线（字段/实例化/tick）与全部探针（`[无双关羽I配置]`/`[无双关羽I状态]`/`[无双关羽I]`）一并删除；此前的残影频率/驱动实验也已撤回，代码库中不再有该模块。
>
> **另（2026-10-23 用户要求"除FPS外的常驻修改全部删除"）：常驻技能探测器 `SkillProbe.as` 整模块删除**——它在每次进图/换武魂时用 `castSkillFromServer` 主动释放武圣之境 I（"即使当前武魂不是关羽也挂 buff"的可行性实验），是"无双关羽进图后自动释放 I 技能"的真正根因（不依赖 F3、空房也放），连同所有 `[技能探测]` dump 日志一并移除。Hook 启动后除 **FPS 自动设 60（F10 循环 30/60/120/180）** 外不再有任何主动修改游戏的行为；快捷键/挂机脚本只在按键启动后才工作。

**无双关羽进图不再自动甩 I**（2026-10-23 用户反馈修复）：`GuanYuCombat` 的 I 释放加了屏内目标门槛——空房进图直接走门/等待（状态"前往下一关"/"等待怪物或下一关传送门"），不把武圣之境领域丢在空房间里；有怪（含 Boss）时仍按自然 CD 续放 I（F3 核心输出手段，早于昨天即有）。

> **领域残影频率：改动已全部撤回（2026-10-23）**——曾实现实验性的"残影弹续命 + `bulletHitTestNow` 直击"提速，用户要求撤回，相关代码（`REALM_HURT_UP`/`PULSE_MS` 等）已从模块移除，本模块不再干预弹道。机制结论存档（日后如需重做可直接取用）：
> - **残影载体**：领域释放后客户端无技能 act/无技能链（21660405 `nextSkill` 为空、斩杀段 216604052 不在客户端任何技能表），持续攻击载体是**领域残影弹道**（`sendPlayerID==我` 的活弹道，快照可见 `自有弹道=12,14…`）；每段命中由客户端时钟驱动，上报走 `sendPlayerID==我` 通道（`SkillActControl.onBulletHitTest:171`）→ 伤害客户端结算。弹道模板改不得（`getShootSkillData` 返回 `clone()`，缓存恒为原值，`DataSkillControl:1037/1016`）。
> - **`m_hitTimes` 段数配额**：总段数在弹道构造时定死 `lifecycle/hitSpace`（`SkillActBullet:49`），每命中一次 `--`，打满即不再命中（`:189-196`）——**改小 `hitSpace` 只会提前打完配额**（实测 1-2 秒后哑火）。
> - **绕配额直击点**：`SkillHitTestControl.bulletHitTestNow(弹道)`（`:173`）公开、无冷却、不查 `m_hitTimes`，命中+`sendBulletHitTestNowMsg` 上报一条龙（`:261`）——可将残影频率改为任意我方节拍。

**F3 挂机路径**：I 本体在挂机中走自然客户端 CD（2026-10-23 撤销无CD后两条路径一致；`CLEAR_I_CD` 常量已随统一引擎重构删除）。

> 机制说明：客户端 CD 只是 `SkillData.coolTime` 字段，唯一拦截点是 `isSkillAlowToCast`（`SkillMeActControl.as:841`）的 `coolTime>0` 判定；清零该字段即可无视 CD 施放。玩家→怪物伤害链路为客户端本地命中检测→上报→服务器结算（`battle-buff-context.txt` 结论 1），故客户端调度的节拍（技能链节流 / buff interval / 弹道按帧）可上调；服务器调度的节拍不可改。

---

## farm/ 目录 — 挂机脚本

### 脚本入口对照

| F 键 | 入口函数 | 启动函数 | 扫描间隔 | 目标数量 |
|------|----------|----------|----------|----------|
| F1 | `toggleCampaign()` | `startCampaign()` | 30s | 10 城 + 3 BOSS |
| F2 | `toggleTM()` | `startTM()` | 30s | 1 BOSS + 3 日常 |
| F3 | `toggleDaily()` | `startDaily()` | 30s | 1 BOSS + 10 日常 |
| F4 | `toggleXS()` | `startXS()` | 30s | 2 日常 + 1 天命兽 |

### 武魂检查（2026-10-23 已放开）

所有 F 键脚本**不再检查/限制出战武魂**：`SoulCombatRegistry.supports()` 恒 true，任意武魂都执行统一攻击逻辑（神孙策仅多蓄力特性）；运行中切换武魂也不再自动停止脚本。副本限制：F3 的 `DailyDungeonPlan.BLOCKED_PASSES` 已于 2026-10-24 **清空**（唯一遗留项 182522 龙穴安魂已放开），F1/F2/F4 本就无副本限制。

J 连段随脚本自动开启/恢复（F1=`_zcJChainAuto`、F2/F4=`_tmJChainAuto`、F3=`_jChainAuto`，详见上文"F1-F4 统一攻击逻辑"）。

---

## 目录结构

```
hook/
├── Hook.as                    # 主入口
├── FarmFight.as               # 50ms 战斗驱动
├── SoulCombatRegistry.as      # 魂类注册表（supports恒true/create分流）
├── SoulCombat.as              # 策略基类
├── SunCeCombat.as             # 神孙策（统一引擎变体）
├── GuanYuCombat.as            # 统一攻击引擎
├── GuanYuSkillRules.as        # 神关羽技能规则（死代码，夹具测试保留）
├── FlyingTrapDodge.as         # 整屏飞行陷阱逃逸（F1-F4共用）
├── BossDodge.as               # Boss攻击规避（启动即加载：协议36870/36866预判危险区，提前走出命中框）
├── JChainBridge.as            # 战斗策略↔J连段静态桥
├── DailyDungeonPlan.as        # 日常本计划
├── DailyCombatRules.as        # 日常本规则
├── DailyCombatControl.as      # 日常本控制
├── DailySettlement.as         # 日常结算
├── DungeonScan.as             # 副本扫描
├── DungeonScanCache.as        # 扫描缓存
├── StarSoulDungeon.as         # 星魂副本
├── BattleTargets.as           # 战斗目标
├── FrameRateControl.as        # 帧率控制
├── HeartProtocolObserver.as   # 心跳观测
├── LocalBattleLink.as         # 本地链接
├── mythkF5.as                 # F5 神话卡
├── mythkF9.as                 # F9 神话卡
├── COMBAT.md                  # 战斗策略文档
├── README.md                  # ← 本文件
└── farm/
    ├── CampaignFarm.as        # F1 城池征战
    ├── TianMingFarm.as        # F2/F4 天命兽/星魂石
    ├── DailyFarm.as           # F3 刷副本（2026-10-24 起不含日常活动）
    ├── DailySettlement.as     # 日常结算
    ├── AIBattle.as            # AI 自动战斗
    ├── BootLoader.as          # 引导加载
    ├── HudPanel.as            # 悬浮面板
    ├── ManualCapture.as       # 手动截屏
    ├── ProtoBridge.as         # 协议桥
    ├── Support.as             # 公共支撑
    └── FriendshipTree.as      # 友谊树
```

---

## 重要约定

1. **所有 AS 文件不参与构建**：`package.json` 中 `build` 仅包含 `npm install`、`npm run backend`、`npm run client`，不涉及 hook 目录
2. **魂类放开**：F1/F2/F3/F4 不再检查/限制武魂（2026-10-23），任意武魂走统一攻击逻辑；神孙策仅多 I 蓄力
3. **副本限制**：F3 的 `DailyDungeonPlan.BLOCKED_PASSES` 已清空（2026-10-24），182522 龙穴安魂也进入计划；F1/F2/F4 无副本限制。若某个副本跑统一策略会卡住，把它填回 `BLOCKED_PASSES` 即可。
4. **I 目标门控**：空房不甩 I（进图直接走门/等待）；有屏内目标时按自然 CD 续放
