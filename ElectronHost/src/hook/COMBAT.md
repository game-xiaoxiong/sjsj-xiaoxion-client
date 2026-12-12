# 共用刷图战斗策略

F1/F2/F3/F4 的本地战斗统一由 `FarmFight` 每 50ms 驱动。
`SoulCombatRegistry` 按当前出战武魂创建策略，未注册武魂在 F1/F2/F4 保留原通用战斗逻辑；F3 拒绝未注册武魂。
F11 开启时仍由现有 AI 托管接管 F1/F2/F4。

## 新增武魂

1. 新建策略类，构造函数接收 `(resolve:Function, log:Function)`。
2. 实现以下接口（参照 `SunCeCombat`、`GuanYuCombat`）：
   - `status:String`：当前状态。
   - `holding:Boolean`：是否正在按住技能键。
   - `attackAndAdvance(now:int, passId:int, serverPortal:int = -1):void`：战斗与走门。
   - `suspend():void`：只松键，保留当前副本的技能状态。
   - `reset():void`：松键并清除本次副本状态。
3. 在 `SoulCombatRegistry.TYPES` 注册武魂 ID 和策略类。无需修改四个快捷键脚本。

## 换房时序

- 793 通知立即调用 `roomChanged()` 松键并清除旧传送门；不停止驱动器。
- 加载期间暂停按键，但不重置策略。加载完成后下一个 50ms 节拍继续。
- 神孙策检测到地图变化后，在首个 CD/资源允许的节拍直接按 I，不等待怪物生成。
- 没有本地固定 1～2 秒的换房等待。游戏加载、帧率及原生按键限制仍会影响实际响应。
- `[神孙策进房I]` 记录从策略检测到新地图至尝试按 I 的耗时，不代表游戏接受或命中时间。

F4 只匹配 `StarSoulDungeon.PASS_ID = 160121`；不可进入时停止，不按名称回退其他副本。

回归测试：`node tools/test-guanyu-daily.js`（真实 Flash/SWF11，假按键和假游戏状态，不登录）。
