package
{
    import flash.display.DisplayObject;
    import flash.display.DisplayObjectContainer;
    import flash.display.Loader;
    import flash.display.Sprite;
    import flash.events.Event;
    import flash.events.IOErrorEvent;
    import flash.events.KeyboardEvent;
    import flash.events.MouseEvent;
    import flash.external.ExternalInterface;
    import flash.net.URLLoader;
    import flash.net.URLLoaderDataFormat;
    import flash.net.URLRequest;
    import flash.net.URLRequestMethod;
    import flash.system.ApplicationDomain;
    import flash.system.LoaderContext;
    import flash.text.TextField;
    import flash.text.TextFormat;
    import flash.ui.Keyboard;
    import flash.utils.ByteArray;
    import flash.utils.clearInterval;
    import flash.utils.describeType;
    import flash.utils.getDefinitionByName;
    import flash.utils.getQualifiedClassName;
    import flash.utils.getTimer;
    import flash.utils.setInterval;

    [SWF(width="1000", height="560", backgroundColor="#000000", frameRate="29")]
    public class Hook extends Sprite
    {

        include "farm/Support.as";

        include "farm/GuideOverlay.as";

        include "farm/BootLoader.as";

        include "farm/HudPanel.as";

        include "farm/ProtoBridge.as";

        include "farm/NetCapture.as";

        include "farm/AIBattle.as";

        include "farm/ManualCapture.as";

        include "farm/CampaignFarm.as";

        include "farm/TianMingFarm.as";

        include "farm/LotusTower.as";

        include "farm/FriendshipTree.as";

        include "farm/DailyFarm.as";

        include "farm/DailySettlement.as";

        include "farm/DailyTasks.as";


        // ===== 基础设施（按键状态 / 脚本实例 / 帧率控制） =====
        private var _t0:int = -1;
        private var _heldKeys:Object = {};
        private var _mythk:mythkF5;
        private var _pk:mythkF9;
        private var _pkCount:int = 1;
        private var _pkAIEnabled:Boolean = false;
        private var _pkTrackEnemy:Boolean = true;
        // 测试PK（公平约战模式）
        private var _tpkCount:int = 1;
        private var _tpkAIEnabled:Boolean = false;
        private var _tpkTrackEnemy:Boolean = true;
        private var _tpkFair:Boolean = true;
        private var _farm:FarmFight;
        private var _frameRateControl:FrameRateControl;
        private var _jChain:JChainFilter;
        private var _jChainTick:int = -1;
        private var _attackRate:AttackRate;
        private var _sx:ShuangXiangAuto;
        private var _soulUp:SoulUpgradeAuto;

        public function Hook()
        {
            super();
            addEventListener(Event.ADDED_TO_STAGE, onAdded);
        }

        private function onAdded(e:Event):void
        {
            removeEventListener(Event.ADDED_TO_STAGE, onAdded);
            _t0 = getTimer();
            stage.addEventListener(KeyboardEvent.KEY_DOWN, onKeyDown, true, 500);
            stage.addEventListener(KeyboardEvent.KEY_DOWN, onKeyDown, false, 500);
            stage.addEventListener(KeyboardEvent.KEY_UP, onKeyUp, true, 500);
            stage.addEventListener(KeyboardEvent.KEY_UP, onKeyUp, false, 500);
            stage.addEventListener(Event.DEACTIVATE, dailyDeactivate);
            stage.addEventListener(Event.ACTIVATE, demoActivate);
            stage.addEventListener(MouseEvent.CLICK, demoClick, true);
            stage.addEventListener(MouseEvent.MOUSE_MOVE, onDragMove);
            stage.addEventListener(MouseEvent.MOUSE_UP, onDragEnd);
            logLine("[功能菜单] Hook 功能请点击窗口底部菜单启动/关闭；键盘快捷键已解绑");
            logLine("[后台学习] 默认关闭，可从底部菜单开启采集");
            _frameRateControl = new FrameRateControl(stage, logLine, fpsExtraText);
            // J连段辅助：模块常驻加载但默认关闭，Ctrl+F1 开启/关闭，挂机脚本运行时自动暂停；
            // F1/F2/F3/F4 运行期间由各脚本自动开启，战斗策略经 JChainBridge 虚拟按住驱动。
            _jChain = new JChainFilter(def, logLine, jChainPaused);
            _jChainTick = setInterval(tickJChain, 40);
            JChainBridge.filter = _jChain;
            logLine("[J连段] 辅助已加载（默认关闭，可从底部菜单开启）：按住J高速连击（清CD/跳前摇/首帧结算伤害）；刷图运行期间可自动开启，采集/AI托管时自动暂停");
            // 攻击频率调整（2026-11-03）：默认关闭，可从窗口底部菜单开启；开启后对
            // 攻击键(I)绑定技能清零/缩放冷却，提升施放频率，并输出技能 id+name。
            _attackRate = new AttackRate(def, logLine);
            logLine("[攻击频率] 辅助已加载（默认关闭，可从底部菜单开启）：清零/缩放 I 技能冷却，提高施放频率");
            // Boss 攻击规避（2026-10-24，启动即安装；取代实测无效的怪物静默方案）：
            // 监听服务器 Boss 出手信号（协议 36870/36866），按 SkillData 命中几何
            // 预判地面危险区，战斗策略提前走出命中框（伤害由服务器结算，但玩家坐标
            // 是客户端上报的，所以提前走位能真免伤）。本宿主要先 boot() 加载游戏本体
            // （BootLoader.as:36 载入当前 ApplicationDomain），此时类定义还不存在，
            // 真正的打补丁由 tickJChain 每 40ms 重试直到成功。
            aiStart();
            boot();
            // 协议抓包：包装所有 g_msgDic 回调，dump 真实服务器回包（重建离线 stub）
            netcapStart();
            // 窗口底部 HTML 功能菜单：直接调用命令，不再依赖模拟按键 / 键盘焦点。
            // JS（game.html 的 preload）拿到 SWF 元素后调 mytCommand("campaign") 等。
            try
            {
                ExternalInterface.addCallback("mytCommand", mytCommand);
                ExternalInterface.addCallback("mytState", mytState);
                ExternalInterface.addCallback("mytTMStart", mytTMStart);
                ExternalInterface.addCallback("mytStarStart", mytStarStart);
                ExternalInterface.addCallback("mytTMDungeons", mytTMDungeons);
                ExternalInterface.addCallback("mytLotusToggle", mytLotusToggle);
                ExternalInterface.addCallback("mytCatchStart", mytCatchStart);
                ExternalInterface.addCallback("mytCatchSouls", mytCatchSouls);
                ExternalInterface.addCallback("mytCatchDiag", mytCatchDiag);
                // 2026-11-29 日常 UI：带配置的一键日常
                ExternalInterface.addCallback("mytDailyStart", mytDailyStart);
                // 日常答题/躲猫猫 → 主控板本机知识库与 AI 回传
                ExternalInterface.addCallback("mytDailyAgentResult", mytDailyAgentResult);
                ExternalInterface.addCallback("mytPKStart", mytPKStart);
                ExternalInterface.addCallback("mytPKTestStart", mytPKTestStart);
                ExternalInterface.addCallback("mytSXStart", mytSXStart);
                ExternalInterface.addCallback("mytPKAIResult", mytPKAIResult);
                // 2026-11-29 卡顿优化：协议抓包默认关闭，可在需要时开关
                ExternalInterface.addCallback("mytNetcapToggle", mytNetcapToggle);
                ExternalInterface.call("mytHookReady");
                ExternalInterface.call("mytDailyBridgeReady");
            }
            catch (e:Error)
            {
                logLine("[菜单] ExternalInterface 注册失败: " + e.message);
            }
        }

        // ===== 按键（只保留底层记录：J连意图、采集示范；功能键全部解绑） =====
        // F1~F12 / Ctrl+F1 不再由键盘触发，统一走窗口底部菜单（runCommand）。
        private function onKeyDown(e:KeyboardEvent):void
        {
            var key:int = int(e.keyCode);
            if (!e.ctrlKey && !e.altKey && !e.shiftKey && _jChain) _jChain.noteKeyDown(key);
            demoKey(e, true);
        }

        // 底部菜单轮询状态：返回 key=1|key=0|... 格式
        public function mytState():String
        {
            var a:Array = [];
            a.push("campaign=" + (_zcOn ? 1 : 0));
            a.push("tm=" + ((_tmOn && !_starOn) ? 1 : 0));
            a.push("tmrunning=" + ((_tmOn && !_starOn) ? 1 : 0));
            a.push("tmmax=" + _tmMaxRounds);
            a.push("star=" + (_starOn ? 1 : 0));
            a.push("starrunning=" + (_starOn ? 1 : 0));
            a.push("starrounds=" + (_starOn ? _tmRounds : 0));
            a.push("starmax=" + (_starOn ? _tmMaxRounds : 0));
            a.push("daily=" + (_dailyOn ? 1 : 0));
            a.push("bonfiretest=" + ((_dtOn && _dtStandalone == "quiz") ? 1 : 0));
            a.push("catchcattest=" + ((_dtOn && _dtStandalone == "catchcat") ? 1 : 0));
            a.push("dtinfo=" + dtDiagnostic());
            // 基础页：当前所在副本 ID（RoomControl.stateData.roomType）
            var curPassId:int = 0;
            try
            {
                var rc0:* = def("control.room.RoomControl");
                var st0:* = rc0 ? rc0["getInstance"]()["stateData"] : null;
                if (st0) curPassId = int(st0["roomType"]);
            }
            catch (e0:Error) { }
            a.push("curpass=" + curPassId);
            try
            {
                a.push("dailyrunning=" + (_dailyOn ? 1 : 0));
                a.push("dailystage=" + _dailyState);
                a.push("dailydungeons=" + dailyDungeonList());
            }
            catch (de:Error) { }
            a.push("capture=" + ((_mythk && _mythk.capturing) ? 1 : 0));
            a.push("pk=" + ((_pk && _pk.running) ? 1 : 0));
            a.push("pkrunning=" + ((_pk && _pk.running) ? 1 : 0));
            a.push("pkrounds=" + (_pk ? _pk.matchCount : 0));
            a.push("pkmax=" + (_pk ? _pk.maxMatches : 1));
            a.push("pkai=" + ((_pk && _pk.aiEnabled) ? 1 : 0));
            a.push("pktrack=" + ((_pk && _pk.trackEnemy) ? 1 : 0));
            a.push("pkstatus=" + (_pk ? _pk.statusText : "未运行"));
            a.push("pkdecision=" + (_pk ? _pk.lastDecision : ""));
            // 测试PK(公平约战)状态复用同一实例，加前缀区分
            a.push("tpkrunning=" + ((_pk && _pk.running) ? 1 : 0));
            a.push("tpkrounds=" + (_pk ? _pk.matchCount : 0));
            a.push("tpkmax=" + (_pk ? _pk.maxMatches : 1));
            a.push("tpkai=" + ((_pk && _pk.aiEnabled) ? 1 : 0));
            a.push("tpktrack=" + ((_pk && _pk.trackEnemy) ? 1 : 0));
            a.push("tpkfair=1");
            a.push("tpkstatus=" + (_pk ? _pk.statusText : "未运行"));
            a.push("tpkdecision=" + (_pk ? _pk.lastDecision : ""));
            a.push("jchain=" + ((_jChain && _jChain.isEnabled) ? 1 : 0));
            a.push("attackrate=" + ((_attackRate && _attackRate.on) ? 1 : 0));
            a.push("collect=" + (_demoOn ? 1 : 0));
            a.push("ai=" + ((_aiAssist || _aiConnecting) ? 1 : 0));
            a.push("fps=" + (_frameRateControl ? _frameRateControl.targetRate : 60));
            a.push("help=" + (_shown ? 1 : 0));
            a.push("tmrounds=" + _tmRounds);
            a.push("tmclears=" + _tmDungeonClears);
            a.push("tmdungeon=" + ((_tmDungeonNames.length > 0 && _tmDungeonIdx < _tmDungeonNames.length)
                ? _tmDungeonNames[_tmDungeonIdx] : ""));
            a.push("stones=" + _starStoneCounts());
            // 星魂石诊断（读不到时用于排查：cls:null / inst:null / noMethod / err:...）
            a.push("stondiag=" + _starDiag);
            a.push("lotusrunning=" + (_lotusOn ? 1 : 0));
            a.push("lotusfloor=" + _lotusFloor);
            a.push("lotusfails=" + _lotusFailures);
            a.push("lotusstatus=" + _lotusState);
            // 基础页：当前出战武魂 + 属性（读不到返回空）
            a.push("soulname=" + _soulName());
            a.push("soulinfo=" + _soulInfo());
            // 魂器捕捉面板：运行状态 + 本次捕获数
            a.push("catchrounds=" + ((_mythk && _mythk.capturing) ? _mythk.dayCatch : 0));
            // 魂器捕捉武魂列表诊断（下拉为空时用于排查）
            a.push("catchdiag=" + (_mythk ? _mythk.catchDiag() : "mythk:null"));
            a.push("catchcalls=" + (_mythk ? _mythk.catchCalls() : 0));
            // 魂器捕捉武魂列表（~ 替代 |，避免与状态串的 | 分隔符冲突），经 mytState 可靠投递
            a.push("catchsouls=" + (_mythk ? _mythk.catchSoulsCached() : ""));
            // 双相归一玩法（其他 → 现时活动）
            a.push("sxrunning=" + ((_sx && _sx.running) ? 1 : 0));
            a.push("sxdone=" + (_sx ? _sx.doneCount : 0));
            a.push("sxleft=" + (_sx ? _sx.leftTimes : 0));
            a.push("sxscore=" + (_sx ? _sx.curScore : 0));
            a.push("sxgoal=" + (_sx ? _sx.curGoal : 40));
            a.push("sxpass=" + (_sx ? _sx.curPass : 0));
            a.push("sxstatus=" + (_sx ? _sx.statusText : "未运行"));
            // 一键升级出战武魂（其他 → 其他功能）
            a.push("soulupgrade=" + ((_soulUp && _soulUp.running) ? 1 : 0));
            a.push("soulupstatus=" + (_soulUp ? _soulUp.statusText : "未运行"));
            return a.join("|");
        }

        public function mytLotusToggle():void
        {
            lotusToggle();
        }

        // 协议抓包开关：默认关闭（卡顿优化），需要抓包时用 JS 调 mytNetcapToggle()
        public function mytNetcapToggle():void
        {
            var on:Boolean = netcapToggle();
            logLine("[抓包] 已" + (on ? "开启" : "关闭") + "（默认关闭，多开时建议保持关闭）");
        }

        // ===== 一键日常（带副本多选 + 功能勾选）=====
        // opts 格式：pass=122902,700003,activity;feat=gift,1,2,3,4,5,6,7,8
        // pass 里的 "activity" 表示动态活动副本；pass 出现但为空 = 不刷副本；
        // feat 出现但为空 = 一个功能都不做（不再有"全不选=全做"）。
        public function mytDailyStart(opts:String):void
        {
            var passTokens:Array = [];
            var featArr:Array = [];
            var hasPass:Boolean = false, hasFeat:Boolean = false;
            var parts:Array = String(opts || "").split(";");
            for (var i:int = 0; i < parts.length; i++)
            {
                var kv:Array = String(parts[i]).split("=");
                if (kv.length != 2) continue;
                if (kv[0] == "pass") { hasPass = true; passTokens = kv[1] ? String(kv[1]).split(",") : []; }
                else if (kv[0] == "feat") { hasFeat = true; featArr = kv[1] ? String(kv[1]).split(",") : []; }
            }
            var passIds:Array = [];
            var includeActivity:Boolean = false;
            for (var k:int = 0; k < passTokens.length; k++)
            {
                if (passTokens[k] == "activity") includeActivity = true;
                else if (int(passTokens[k]) > 0) passIds.push(int(passTokens[k]));
            }
            DailyDungeonPlan.setUserPasses(hasPass ? passIds : null);
            DailyDungeonPlan.setUserIncludeActivity(includeActivity);
            if (hasFeat)
            {
                var states:Array = [];
                var gift:Boolean = false;
                for (var j:int = 0; j < featArr.length; j++)
                {
                    if (featArr[j] == "gift") gift = true;
                    else states.push(int(featArr[j]));
                }
                giftEnabled = gift;
                setEnabledStates(states);
            }
            else
            {
                giftEnabled = true;
                setEnabledStates(null);
            }
            logLine("[一键日常] 副本=" + (hasPass ? passIds.join(",") + (includeActivity ? ",活动" : "") : "全部")
                + "；功能=" + (hasFeat ? featArr.join(",") : "全部"));
            runCommand("daily");
        }

        public function mytDailyAgentResult(kind:String, requestId:String, resultJson:String):Boolean
        {
            return dtAgentResult(kind, requestId, resultJson);
        }

        public function mytPKStart(opts:String):void
        {
            _pkCount = 1;
            _pkAIEnabled = false;
            _pkTrackEnemy = true;
            var parts:Array = String(opts || "").split(";");
            for each (var part:String in parts)
            {
                var kv:Array = part.split("=");
                if (kv.length != 2) continue;
                if (kv[0] == "count") _pkCount = Math.max(1, Math.min(999, int(kv[1])));
                else if (kv[0] == "ai") _pkAIEnabled = String(kv[1]) == "1";
                else if (kv[0] == "track") _pkTrackEnemy = String(kv[1]) == "1";
            }
            runCommand("pk_config");
        }

        // 测试PK（公平约战模式）：opts=count=1;ai=0;track=1;fair=1
        public function mytPKTestStart(opts:String):void
        {
            _tpkCount = 1;
            _tpkAIEnabled = false;
            _tpkTrackEnemy = true;
            _tpkFair = true;
            var parts:Array = String(opts || "").split(";");
            for each (var part:String in parts)
            {
                var kv:Array = part.split("=");
                if (kv.length != 2) continue;
                if (kv[0] == "count") _tpkCount = Math.max(1, Math.min(999, int(kv[1])));
                else if (kv[0] == "ai") _tpkAIEnabled = String(kv[1]) == "1";
                else if (kv[0] == "track") _tpkTrackEnemy = String(kv[1]) == "1";
                else if (kv[0] == "fair") _tpkFair = String(kv[1]) == "1";
            }
            runCommand("pk_test_config");
        }

        public function mytPKAIResult(requestId:String, resultJson:String):void
        {
            if (_pk) _pk.acceptAIResult(requestId, resultJson);
        }

        // 双相归一玩法（其他 → 现时活动）：opts=action=toggle|stop
        public function mytSXStart(opts:String):void
        {
            var action:String = "toggle";
            var parts:Array = String(opts || "").split(";");
            for each (var part:String in parts)
            {
                var kv:Array = String(part).split("=");
                if (kv.length == 2 && kv[0] == "action") action = String(kv[1]);
            }
            if (action == "stop")
            {
                ensureSX().stop("已手动停止");
            }
            else if (ensureSX().running)
            {
                ensureSX().stop("已手动停止");
            }
            else
            {
                stopOtherScripts("shuangxiang");
                ensureSX().start();
            }
            hudUpdate();
        }

        private function sxToggleFromMenu():void
        {
            mytSXStart("action=toggle");
        }

        // 日常副本列表（给菜单多选框）：id|名称~id|名称…
        // 名称优先取游戏运行时配置（与 DailyDungeonPlan.jobs() 同源），失败回退到内置中文名。
        private function dailyDungeonList():String
        {
            var fallback:Object = {
                "122902": "神君营副本", "217942": "神君营副本", "217922": "神君营副本",
                "700003": "兵贵神速", "710003": "秣马厉兵", "730002": "剑冢",
                "181082": "灵武秘境", "280032": "堕落树妖（简单）", "280041": "持戒修身", "290092": "天命神鹿",
                "290042": "天命鲮龙", "290094": "每日副本 290094", "290142": "天命巨蟒"
            };
            // 不再读游戏运行时模型：菜单副本名已内置在 game-preload.js，
            // 这里只给其它消费者一个稳定的静态列表，避免 mytState 依赖游戏类。
            var out:Array = [];
            var ids:Array = DailyDungeonPlan.PASSES.concat(DailyDungeonPlan.LAST_PASSES);
            for (var i:int = 0; i < ids.length; i++)
            {
                var id:int = int(ids[i]);
                out.push(String(id) + "|" + (fallback[String(id)] || String(id)));
            }
            return out.join("~");
        }

        // 7 种星魂碎片总数量（地水火风暗电冰），给底部菜单"星魂"子页实时显示。
        // 与游戏「神将星魂」面板顶部完全一致：每色碎片数 = g_orbmentList[color * 1000]。
        // 源码：func/newOrbment/NewOrbmentPageStone.as refreshSepith()
        //   m_sepithNum[i].text = OrbmentModule.getInstance().getItemNum((i+1) * 1000)
        //   （getItemNum(id) = GameData.g_orbmentList[id]，id 是单个"星魂碎片"物品的 itemId）
        // 注意：不能对 g_orbmentList 按 stone.color 求和 —— g_orbmentList 含所有星魂相关物品
        //   （不止 7 个碎片），求和会偏大；也不能用 m_itemCountArr（只含 0→正 的石头，不完整）。
        // 每 5s 重读一次（7 次 Dictionary 查找），期间返回缓存。
        private var _starDiag:String = "";
        private var _starCache:String = "";
        private var _starCacheAt:int = 0;
        private function _starStoneCounts():String
        {
            if (getTimer() - _starCacheAt < 5000) return _starCache;
            _starCacheAt = getTimer();
            _starDiag = "";
            try
            {
                var gd:* = def("data.GameData");
                if (!gd || !gd["g_orbmentList"]) { _starDiag = "gd:null"; _starCache = ""; return ""; }
                var list:* = gd["g_orbmentList"];
                var a:Array = [];
                for (var t:int = 1; t <= 7; t++)
                {
                    a.push(String(int(list[t * 1000])));
                }
                _starCache = a.join(",");
                _starDiag = "ok n=" + _starCache;
                return _starCache;
            }
            catch (err:Error)
            {
                _starDiag = "err:" + err.message;
                _starCache = "";
                return "";
            }
            return "";
        }

        // 安全检测对象是否有某属性/方法（不抛 #1069）。
        private function _hasMethod(obj:*, name:String):Boolean
        {
            try
            {
                return obj[name] != null;
            }
            catch (err:Error)
            {
                return false;
            }
            return false;
        }

        // 天命兽副本下拉列表：id|名称,id|名称,...（给 HTML 菜单用）
        public function mytTMDungeons():String
        {
            var a:Array = [];
            for (var i:int = 0; i < TM_DUNGEON_IDS.length; i++)
            {
                a.push(String(TM_DUNGEON_IDS[i]) + "|" + String(TM_DUNGEON_NAMES[i]));
            }
            return a.join(",");
        }

        // 天命兽"开始/关闭"按钮：opts = count=N;dungeon=ID;fruit=0/1;soul=0/1
        public function mytTMStart(opts:String):void
        {
            var count:int = 0;
            var dungeon:int = 0;
            var fruit:Boolean = true;
            var soul:Boolean = true;
            var parts:Array = String(opts || "").split(";");
            for (var i:int = 0; i < parts.length; i++)
            {
                var kv:Array = String(parts[i]).split("=");
                if (kv.length != 2) continue;
                var k:String = String(kv[0]);
                var v:String = String(kv[1]);
                if (k == "count") count = int(v);
                else if (k == "dungeon") dungeon = int(v);
                else if (k == "fruit") fruit = (v == "1");
                else if (k == "soul") soul = (v == "1");
            }
            // 停止不需要校验；启动要走和 runCommand 一样的"先进入游戏"检查
            if (!_tmOn)
            {
                var gd:* = def("data.GameData");
                if (!gd || !gd["me"] || Number(gd["me"]["maxHP"]) <= 0)
                {
                    logLine("[菜单] 请进入游戏后再启动脚本");
                    ExternalInterface.call("mytNotify", "请先进入游戏，再点此功能");
                    return;
                }
            }
            tmStartConfigured(count, dungeon, fruit, soul);
        }

        // 星魂"开始/关闭"按钮：opts = count=N;fruit=0/1
        public function mytStarStart(opts:String):void
        {
            var count:int = 0;
            var fruit:Boolean = true;
            var parts:Array = String(opts || "").split(";");
            for (var i:int = 0; i < parts.length; i++)
            {
                var kv:Array = String(parts[i]).split("=");
                if (kv.length != 2) continue;
                var k:String = String(kv[0]);
                var v:String = String(kv[1]);
                if (k == "count") count = int(v);
                else if (k == "fruit") fruit = (v == "1");
            }
            // 停止不需要校验；启动要走和 runCommand 一样的"先进入游戏"检查
            if (!_tmOn)
            {
                var gd:* = def("data.GameData");
                if (!gd || !gd["me"] || Number(gd["me"]["maxHP"]) <= 0)
                {
                    logLine("[菜单] 请进入游戏后再启动脚本");
                    ExternalInterface.call("mytNotify", "请先进入游戏，再点此功能");
                    return;
                }
            }
            starStartConfigured(count, fruit);
        }

        // 魂器捕捉"开始/关闭"按钮：opts = soul=ID（必须指定武魂，不再自动选魂）
        public function mytCatchStart(opts:String):void
        {
            var soul:int = 0;
            var parts:Array = String(opts || "").split(";");
            for (var i:int = 0; i < parts.length; i++)
            {
                var kv:Array = String(parts[i]).split("=");
                if (kv.length != 2) continue;
                if (String(kv[0]) == "soul") soul = int(kv[1]);
            }
            // 停止不需要校验；启动要走和 runCommand 一样的"先进入游戏"检查
            if (!_mythk || !_mythk.capturing)
            {
                // 用户要求不再自动选魂：必须由下拉框指定武魂
                if (soul <= 0)
                {
                    logLine("[菜单] 请先选择要捕捉的武魂");
                    ExternalInterface.call("mytNotify", "请先在下方下拉框选择要捕捉的武魂");
                    return;
                }
                var gd:* = def("data.GameData");
                if (!gd || !gd["me"] || Number(gd["me"]["maxHP"]) <= 0)
                {
                    logLine("[菜单] 请进入游戏后再启动脚本");
                    ExternalInterface.call("mytNotify", "请先进入游戏，再点此功能");
                    return;
                }
            }
            var mk:mythkF5 = ensureMythk();
            mk.setTargetSoul(soul);
            if (mk.capturing)
            {
                logLine("[菜单] 魂器捕捉关闭");
            }
            else
            {
                logLine("[菜单] 魂器捕捉启动（指定武魂 " + soul + "）");
                stopOtherScripts("capture");
            }
            mk.toggleCapture();
        }

        // 魂器捕捉武魂列表：itemId|GodName,itemId|GodName,...（给 HTML 菜单"指定武魂"下拉用）
        public function mytCatchSouls():String
        {
            var mk:mythkF5 = ensureMythk();
            return mk.catchSoulList();
        }

        // 魂器捕捉武魂列表诊断（下拉为空时排查：ctrl:null / cfg:noCfg / n=0 等）
        public function mytCatchDiag():String
        {
            var mk:mythkF5 = ensureMythk();
            return mk.catchDiag();
        }

        // ===== 基础页：当前出战武魂 + 属性 =====
        // 用游戏自己的属性计算器（SoulAttrCalculater，出战面板同源），保证数值/顺序一致：
        //   calcAttr(ball) 后 getFinalAttr(0..7) = 气血/内力/攻击/防御/暴击/闪避/坚韧/命中，
        //   getEquipAttr(i) 为装备加成（面板上 "( +xxx )"）。
        // 不缓存：每 800ms 轮询重读，切换武魂/属性变化立即反映。

        private function _battleSoul():*
        {
            try
            {
                var sm:* = def("data.soul.SoulModel");
                var gd:* = def("data.GameData");
                if (!sm || !gd || !gd["me"]) return null;
                var inst:* = sm["getInstance"]();
                if (!inst) return null;
                // 优先取"当前展示"的武魂：玩家在武魂面板点选哪个，属性面板就显示哪个，
                // 切换武魂时 curShowSoul 随之变化（比 getCurSoulId 更贴近"出战武魂"展示）。
                var show:* = inst["curShowSoul"];
                if (show) return show;
                if (!inst["getSoul"]) return null;
                var sid:int = 0;
                try { sid = int(inst["getCurSoulId"]()); } catch (e:Error) { }
                if (sid <= 0) sid = int(gd["me"]["slotID"]);
                if (sid <= 0) return null;
                return inst["getSoul"](sid);
            }
            catch (e:Error) { }
            return null;
        }

        private function _soulName():String
        {
            var soul:* = _battleSoul();
            if (!soul) return "";
            try
            {
                if (soul["name"]) return String(soul["name"]);
                if (soul["ball"] && soul["ball"]["name"]) return String(soul["ball"]["name"]);
                var gd:* = def("data.GameData");
                if (gd && gd["g_soulKeyBox"])
                {
                    var key:* = gd["g_soulKeyBox"]["getValue"](int(soul["itemId"]));
                    if (key && key["name"]) return String(key["name"]);
                }
                if (soul["GodName"]) return String(soul["GodName"]);
            }
            catch (e:Error) { }
            return String(soul["itemId"] || "");
        }

        // 与游戏出战属性面板一致：等级 + 8 项最终属性（含装备加成）。
        private function _soulInfo():String
        {
            var soul:* = _battleSoul();
            if (!soul) return "";
            var ball:* = soul["ball"];
            var out:Array = [];
            try
            {
                var lv:int = ball ? int(ball["soulBallLv"]) : 0;
                if (lv > 0) out.push("等级 " + lv);
                var sac:* = def("data.soulAttrCalculater.SoulAttrCalculater");
                if (sac && ball)
                {
                    var inst:* = sac["getInstance"]();
                    if (inst && inst["calcAttr"] && inst["getFinalAttr"])
                    {
                        inst["calcAttr"](ball);
                        var names:Array = ["气血", "内力", "攻击", "防御", "暴击", "闪避", "坚韧", "命中"];
                        for (var i:int = 0; i < names.length; i++)
                        {
                            var v:int = int(inst["getFinalAttr"](i));
                            if (v == 0) continue;
                            var eq:int = 0;
                            try { if (inst["getEquipAttr"]) eq = int(inst["getEquipAttr"](i)); } catch (e:Error) { }
                            out.push(String(names[i]) + " " + v + (eq > 0 ? "(+" + eq + ")" : ""));
                        }
                    }
                }
            }
            catch (e:Error) { }
            // 计算器不可用时（早期加载）回退到 describeType 启发式，至少给出等级
            if (out.length <= 1)
            {
                try
                {
                    if (ball)
                    {
                        var fb:Array = _pickSoulAttrs(ball, describeType(ball));
                        if (fb.length > 0) out = out.concat(fb);
                    }
                }
                catch (e2:Error) { }
            }
            return out.length > 0 ? out.join("　") : "无属性数据";
        }

        private function _pickSoulAttrs(obj:*, x:XML):Array
        {
            var out:Array = [];
            var seen:Object = {};
            var map:Array = [
                { re: /atk|attack|gong|gongji|wuli/i, label: "攻击" },
                { re: /def|defense|fang|fangyu/i, label: "防御" },
                { re: /hp|life|blood|shengming|maxhp/i, label: "生命" },
                { re: /crit|baoji/i, label: "暴击" },
                { re: /speed|sudu/i, label: "速度" },
                { re: /hit|mingzhong/i, label: "命中" },
                { re: /dodge|miss|shanbi/i, label: "闪避" },
                { re: /power|fight|zhanli/i, label: "战力" }
            ];
            var names:Array = [];
            var n:XML;
            if (x)
            {
                for each (n in x..variable) names.push(String(n.@name));
                for each (n in x..accessor) names.push(String(n.@name));
            }
            for (var i:int = 0; i < names.length && out.length < 6; i++)
            {
                var nm:String = String(names[i]);
                if (nm == "itemId" || nm == "index" || nm == "soulBallLv" || nm == "name"
                    || nm == "type" || nm == "country" || nm == "weaponType") continue;
                var v:* = obj[nm];
                var num:Number = Number(v);
                if (!isFinite(num) || num == 0) continue;
                for (var j:int = 0; j < map.length; j++)
                {
                    if (map[j].re.test(nm) && !seen[map[j].label])
                    {
                        seen[map[j].label] = true;
                        out.push(map[j].label + " " + num);
                        break;
                    }
                }
            }
            return out;
        }

        // ===== 底部 HTML 功能菜单的命令分发（键盘已解绑） =====
        // 外部（JS）调用入口；cmd 取值对应菜单按钮的 data-cmd。
        public function mytCommand(cmd:String):void
        {
            try { runCommand(String(cmd || "").toLowerCase()); }
            catch (err:Error) { logLine("[菜单] 命令失败 " + cmd + ": " + err.message); }
        }

        private function runCommand(cmd:String):void
        {
            // 这几个不要求"已进入游戏"，菜单随时可点
            if (cmd == "help") { logLine("[菜单] 帮助面板"); toggleHelp(); hudUpdate(); return; }
            if (cmd == "collect") { logLine("[菜单] 采集上报"); toggleDemo(); hudUpdate(); return; }
            if (cmd == "ai") { aiToggle(); hudUpdate(); return; }
            if (cmd == "jchain") { if (_jChain) _jChain.toggleEnabled(); hudUpdate(); return; }
            if (cmd == "fps") { if (_frameRateControl) _frameRateControl.toggleRate(); return; }
            if (cmd == "lotus") { lotusToggle(); return; }

            var gd:* = def("data.GameData");
            if (!gd || !gd["me"] || Number(gd["me"]["maxHP"]) <= 0)
            {
                logLine("[菜单] 请进入游戏后再启动脚本");
                // 提示显示在窗口菜单条上，否则用户只看到"点了没反应"
                ExternalInterface.call("mytNotify", "请先进入游戏，再点此功能");
                return;
            }
            switch (cmd)
            {
                case "campaign":
                    logLine("[菜单] 城池征战（" + (_zcOn ? "停止" : "启动") + "）");
                    if (!_zcOn) stopOtherScripts("campaign");
                    toggleCampaign(); break;
                case "tm":
                    logLine("[菜单] 天命兽剧情副本（" + (_tmOn && !_starOn ? "停止" : "启动") + "）");
                    if (_starOn) tmStop("切换到天命兽剧情副本");
                    if (!_tmOn) stopOtherScripts("tm");
                    toggleTM(); break;
                case "daily":
                    logLine("[菜单] 刷日常本（" + (_dailyOn ? "停止" : "启动") + "）");
                    if (!_dailyOn) stopOtherScripts("daily");
                    toggleDaily(); break;
                case "bonfire_test":
                    if (_dtOn && _dtStandalone == "quiz") dtStop("用户停止煮酒答题测试");
                    else { stopOtherScripts("bonfire_test"); dtStartStandalone("quiz"); }
                    break;
                case "catchcat_test":
                    if (_dtOn && _dtStandalone == "catchcat") dtStop("用户停止躲猫猫测试");
                    else { stopOtherScripts("catchcat_test"); dtStartStandalone("catchcat"); }
                    break;
                case "shuangxiang":
                    sxToggleFromMenu(); break;
                case "soul_upgrade":
                    logLine("[菜单] 一键升级出战武魂（" + ((_soulUp && _soulUp.running) ? "停止" : "启动") + "）");
                    if (!_soulUp || !_soulUp.running) stopOtherScripts("soul_upgrade");
                    ensureSoulUp().toggle(); break;
                case "star":
                    logLine("[菜单] 刷星魂石（" + (_starOn ? "停止" : "启动") + "）");
                    if (!_starOn) stopOtherScripts("star");
                    starStartConfigured(_tmMaxRounds, _tmUseFruit); break;
                case "capture":
                    logLine("[菜单] 魂器捕捉");
                    if (!_mythk || !_mythk.capturing) stopOtherScripts("capture");
                    ensureMythk().toggleCapture(); break;
                case "pk":
                    logLine("[菜单] 校场PK");
                    if (!_pk || !_pk.running) stopOtherScripts("pk");
                    ensurePK().startConfigured(1, false, true); break;
                case "pk_config":
                    if (!_pk || !_pk.running) stopOtherScripts("pk");
                    ensurePK().startConfigured(_pkCount, _pkAIEnabled, _pkTrackEnemy); break;
                case "pk_test_config":
                    if (!_pk || !_pk.running) stopOtherScripts("pk_test");
                    ensurePK().startTestConfigured(_tpkCount, _tpkAIEnabled, _tpkTrackEnemy, _tpkFair); break;
                case "attackrate":
                    logLine("[菜单] 攻击频率调整（" + (ensureAttackRate().on ? "停止" : "启动") + "）");
                    ensureAttackRate().toggle(); break;
            }
            hudUpdate();
        }

        private function stopOtherScripts(next:String):void
        {
            if (_demoOn) demoStop("自动脚本运行，暂停手动采集");
            if (next != "campaign" && _zcOn) zcStop("切换脚本");
            if (next != "tm" && _tmOn) tmStop("切换脚本");
            if (next != "daily" && _dailyOn) dailyStop("切换脚本");
            if (_dtOn && !_dailyOn) dtStop("切换脚本");
            if (next != "capture" && _mythk && _mythk.capturing) _mythk.stopCapture("切换脚本");
            if (next != "pk" && next != "pk_test" && _pk && _pk.running) _pk.stop("切换脚本");
            if (next != "shuangxiang" && _sx && _sx.running) _sx.stop("切换脚本");
            if (next != "soul_upgrade" && _soulUp && _soulUp.running) _soulUp.stop("切换脚本");
        }

        private function ensureMythk():mythkF5
        {
            if (!_mythk)
            {
                _mythk = new mythkF5(stage, hudUpdate, logLine);
            }
            return _mythk;
        }

        private function ensurePK():mythkF9
        {
            if (!_pk) _pk = new mythkF9(stage, hudUpdate, logLine);
            return _pk;
        }

        private function ensureAttackRate():AttackRate
        {
            if (!_attackRate) _attackRate = new AttackRate(def, logLine);
            return _attackRate;
        }

        private function ensureSX():ShuangXiangAuto
        {
            if (!_sx) _sx = new ShuangXiangAuto(def, logLine, stage);
            return _sx;
        }

        private function ensureSoulUp():SoulUpgradeAuto
        {
            if (!_soulUp) _soulUp = new SoulUpgradeAuto(def, logLine, stage);
            return _soulUp;
        }

        // ===== J连段辅助（常驻、按住攻击键生效；挂机运行时自动暂停） =====
        private function tickJChain():void
        {
            if (_jChain) _jChain.tick();
            // Boss 规避补丁：游戏本体加载完成前类定义不存在，install() 返回 false；
            // 装成功后每次调用直接返回 true（幂等）。
            // 2026-11-01 实测：SkillActOtherRoleControl.getInstance() 首次构造可能抛异常
            // （依赖 CatchCatCheck/Global/SceneManager 未就绪），
            // 必须 try/catch 隔离，避免一个补丁失败拖死另一个。
            try { BossDodge.install(def, logLine); }
            catch (err:Error) { if (String(err.message).indexOf("1010") < 0) logLine("[Boss规避] install异常: " + err.message); }
            // 常驻隐藏"点击这里 返回神将世界哦！！"遮罩（内部 700ms 节流）
            killGuideOverlayGlobal(getTimer());
        }

        private function jChainPaused():Boolean
        {
            // F1/F2/F3/F4 运行期间不暂停：各脚本会自动开启 J连段，由战斗策略虚拟
            // 按住驱动（技能空档期追打J）；采集/PK/AI托管照旧暂停。
            return Boolean(_demoOn
                || (_mythk && _mythk.capturing) || (_pk && _pk.running) || _lotusOn || aiOwnsCombat()
                || (_sx && _sx.running));
        }

        // F1/F2/F3/F4 共用的离线刷图战斗核心（技能CD/怪物位置/传送门 异步感知 + 优先级仲裁）
        private function farm():FarmFight
        {
            if (!_farm) _farm = new FarmFight(def, logLine, stage);
            return _farm;
        }

        private function onKeyUp(e:KeyboardEvent):void
        {
            if (_jChain) _jChain.noteKeyUp(int(e.keyCode));
            demoKey(e, false);
        }
    }
}
