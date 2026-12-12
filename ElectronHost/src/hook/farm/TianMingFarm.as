        // ================================================================
        // F2 天命兽剧情副本 / F4 星魂石（F2、F4）—— Hook.as 的片段文件。
        // 由 Hook.as 中的  include "farm/TianMingFarm.as";
        // 在编译期内联进 Hook 类，字段/方法仍属于同一个类。
        // ================================================================

        // ===== F2 天命兽 常量与状态 =====
        private static const TM_OFF:int = 0;
        private static const TM_PREP:int = 1;         // 准备（检查体力/能量）
        private static const TM_MAP:int = 2;          // 打开天命兽地图
        private static const TM_SELECT:int = 3;       // 选择下一个剧情副本
        private static const TM_ENTER:int = 4;        // 进入副本（建房+进本）
        private static const TM_LOADING:int = 5;      // 等待加载进场景
        private static const TM_FIGHT:int = 6;        // 战斗中（蓄力I+等AI推关）
        private static const TM_EVALUATE:int = 7;     // 评价面板（点击快进）
        private static const TM_REWARD:int = 8;       // 抽牌奖励（选卡+确定）
        private static const TM_EXIT:int = 9;         // 退出副本
        private static const TM_GP:int = 10;          // 能量满→GP升级武魂
        private static const TM_RETRY:int = 11;
        private static const TM_CLOSE_POPUP:int = 12; // 关闭弹出的解放对话框

        private static const TM_TICK_MS:int = 500;
        private static const TM_PREP_WAIT:int = 2000;
        private static const TM_MAP_WAIT:int = 4000;
        private static const TM_SELECT_WAIT:int = 2000;
        private static const TM_ENTER_WAIT:int = 8000;
        private static const TM_LOADING_TIMEOUT:int = 45000;
        private static const TM_FIGHT_TIMEOUT:int = 300000;  // 单副本5分钟
        private static const TM_EVALUATE_WAIT:int = 12000;
        private static const TM_REWARD_WAIT:int = 15000;
        private static const TM_EXIT_WAIT:int = 6000;
        private static const TM_GP_WAIT:int = 5000;
        private static const TM_RETRY_WAIT:int = 5000;
        private static const TM_I_HOLD_MS:int = 3100;        // I技能蓄力3秒+
        private static const TM_I_GAP_MS:int = 1500;         // 蓄力间隔
        private static const TM_POPUP_CHECK_MS:int = 800;    // 弹窗检查间隔
        private static const TM_VIT_MIN:int = 10;            // 低于此体力先吃果
        private static const TM_SOUL_MAX:int = 100;

        // ===== 天命兽剧情副本硬编码列表（来自 dungeon-list.txt）=====
        // 28个剧情副本，按区域分组：天命鲮龙(200)、天命神鹿(209)、天命巴蛇(210)、
        // 天命风狐(212)、天命夔牛(214)、天命蜈蚣(215)、天命蛊雕(216)
        private static const TM_DUNGEON_IDS:Array = [
            290001, 290011, 290021, 290031,  // 天命鲮龙
            290051, 290061, 290071, 290081,  // 天命神鹿
            290101, 290111, 290121, 290131,  // 天命巴蛇
            290151, 290161, 290171, 290181,  // 天命风狐
            290201, 290211, 290221, 290231,  // 天命夔牛
            290251, 290261, 290271, 290281,  // 天命蜈蚣
            290301, 290311, 290321, 290331   // 天命蛊雕
        ];
        private static const TM_DUNGEON_NAMES:Array = [
            "张宝心魔", "鲁肃心魔", "黄月英心魔", "大乔心魔",
            "郭女王心魔", "张苞心魔", "曹操心魔", "华佗心魔",
            "郭淮心魔", "神周瑜心魔", "陈宫心魔", "魔曹操心魔",
            "关羽心魔", "张飞心魔", "刘备心魔", "诸葛亮心魔",
            "张辽心魔", "王异心魔", "乐进心魔", "夏侯惇心魔",
            "周瑜心魔", "太史慈心魔", "韩当心魔", "孙坚心魔",
            "吕布心魔", "张绣心魔", "袁绍心魔", "南华仙人心魔"
        ];
        private static const TM_DUNGEON_GROUPS:Array = [
            200, 200, 200, 200,
            209, 209, 209, 209,
            210, 210, 210, 210,
            212, 212, 212, 212,
            214, 214, 214, 214,
            215, 215, 215, 215,
            216, 216, 216, 216
        ];

        private var _tmPortalFrom28724:Boolean = false;

        // ===== F2 天命兽剧情副本 状态 =====
        private var _tmOn:Boolean = false;
        private var _tmJChainAuto:Boolean = false;           // F2/F4自动开启过J连段（结束时恢复原状态）
        private var _starOn:Boolean = false;
        private var _starVitalityTries:int = 0;
        private var _tmState:int = TM_OFF;
        private var _tmSince:int = 0;
        private var _tmTickId:int = -1;
        private var _tmMsg:String = "未运行（F2 开启）";
        private var _tmHooked:Boolean = false;
        private var _tmRounds:int = 0;           // 完成的剧情副本次数
        private var _tmDungeonIdx:int = 0;       // 当前刷到第几个剧情副本
        private var _tmDungeonList:Array = [];   // 剧情副本id列表
        private var _tmDungeonInfoList:Array = []; // 剧情副本详细信息（id+名称+区域）
        private var _tmDungeonNames:Array = [];  // 剧情副本名称（与列表同下标，未知为空）
        private var _tmStage:int = 0;            // 当前关卡(1-3)
        private var _tmLastInRoom:Boolean = false;
        private var _tmLastSkill:int = 0;
        private var _tmJKeyUpAt:int = 0;         // J普攻松开时间
        private var _tmChargeStart:int = 0;      // I技能蓄力开始时间
        private var _tmCharging:Boolean = false;
        private var _tmChargeCount:int = 0;      // 已完成蓄力次数
        private var _tmRewardHandled:Boolean = false;
        private var _tmEvalHandled:Boolean = false;
        private var _tmGpBusy:Boolean = false;
        private var _tmGpSlot:int = 0;
        private var _tmVitUsedAt:int = 0;
        private var _tmHeartbeat:int = 0;
        private var _tmEnterAttempts:int = 0;
        private var _tmDiscoverTried:Boolean = false;
        private var _tmPortalId:int = -1;       // 当前已显示的传送门id（28724回包）
        private var _tmPortalAt:int = 0;        // 传送门出现时间
        private var _tmStageEnterAt:int = 0;    // 当前关卡进入时间
        private var _tmEnterFails:int = 0;      // 当前进本失败次数（超时/被拒）
        private var _tmDungeonClears:int = 0;   // 当前副本已刷次数
        private var _tmReviveClicked:Boolean = false; // 本死亡已点过复活按钮
        private var _tmReviveAt:int = 0;        // 最近一次点复活的时间
        private static const TM_CLEARS_PER_DUNGEON:int = 10; // 每副本刷10次再换下一个
        // 窗口菜单配置（mytTMStart）
        private var _tmMaxRounds:int = 0;        // 0=无限次
        private var _tmSelectedDungeon:int = 0;  // 0=全部
        private var _tmUseFruit:Boolean = true;  // 体力不足时吃活力果
        private var _tmUseSoulUpgrade:Boolean = true; // 能量满时武魂升级

        // ===== F2 天命兽剧情副本 =====
        // 流程：PREP(体力/能量维护) → MAP(开天命兽图) → SELECT(取下一个剧情id)
        //       → ENTER(requestAccessToOnePass+进本) → LOADING → FIGHT(蓄力I/CD跑位/走向传送门)
        //       → EVALUATE(点快进) → REWARD(抽牌+确定) → EXIT(leaveInstance) → 循环
        // 能量满(nowExp>=maxExp) → GP升备选武魂；体力不足 → 吃活力果
        // 窗口菜单启动天命兽：先应用配置，再走和原来完全一样的 toggleTM
        private function tmStartConfigured(count:int, dungeon:int, fruit:Boolean, soul:Boolean):void
        {
            _tmMaxRounds = count < 0 ? 0 : count;
            _tmSelectedDungeon = dungeon < 0 ? 0 : dungeon;
            _tmUseFruit = fruit;
            _tmUseSoulUpgrade = soul;
            toggleTM(false);
        }

        // 窗口菜单启动星魂石：先应用配置（吃活力果 / 刷副本次数），再走和原来完全一样的 toggleTM
        private function starStartConfigured(count:int, fruit:Boolean):void
        {
            _tmMaxRounds = count < 0 ? 0 : count;
            _tmUseFruit = fruit;
            toggleTM(true);
        }

        private function toggleTM(star:Boolean = false):void
        {
            if (_tmOn)
            {
                tmStop("用户按 " + (_starOn ? "F4" : "F2") + " 停止（完成 " + _tmRounds + " 轮）");
                return;
            }
            // 与城池征战互斥
            if (_zcOn)
            {
                logLine("[天命兽] 城池征战运行中，先 F1 关闭再开天命兽");
                return;
            }
            // F2/F4运行期间自动开启J连段（2026-10-23 统一攻击）：战斗策略在技能空档期
            // 虚拟按住J追打；流程结束时恢复用户原开关状态（我们开的才关）。
            if (_jChain && !_jChain.isEnabled) { _jChain.toggleEnabled(); _tmJChainAuto = true; }
            tmInstallHooks();
            _starOn = star;
            _starVitalityTries = 0;
            _tmOn = true;
            _tmRounds = 0;
            _tmDungeonIdx = 0;
            _tmDungeonList = [];
            _tmDungeonInfoList = [];
            _tmDungeonNames = [];
            _tmDungeonClears = 0;
            _tmEnterFails = 0;
            _tmReviveClicked = false;
            _tmStage = 0;
            _tmChargeCount = 0;
            _tmCharging = false;
            _tmRewardHandled = false;
            _tmEvalHandled = false;
            _tmGpBusy = false;
            _tmDiscoverTried = false;
            _tmHeartbeat = getTimer();
            _tmLastInRoom = zcIsInRoom();
            aiNewSession(_starOn ? "启动 F4 刷星魂石" : "启动 F2 天命兽剧情副本");
            if (_starOn)
                logLine("[星魂石] F4启动：只循环副本 Code=160121");
            else
                logLine("[天命兽] 天命兽剧情启动：先检查体力/能量…");
            logLine("[天命兽战斗] 托管=" + aiModeName() + "（可从底部菜单切换AI）");
            tmSetState(TM_PREP);
            if (_tmTickId < 0)
            {
                _tmTickId = setInterval(tmTick, TM_TICK_MS);
            }
            hudUpdate();
        }

        private function tmStop(msg:String):void
        {
            var feature:String = _starOn ? "星魂石" : "天命兽剧情";
            _tmOn = false;
            if (_tmTickId >= 0)
            {
                clearInterval(_tmTickId);
                _tmTickId = -1;
            }
            tmReleaseMove();
            tmSetState(TM_OFF);
            if (_farm) _farm.reset();
            JChainBridge.clear();
            if (_tmJChainAuto && _jChain && _jChain.isEnabled) _jChain.toggleEnabled();
            _tmJChainAuto = false;
            _tmMsg = "已停止：" + msg;
            _starOn = false;
            logLine("[" + feature + "] 停止：" + msg);
            hudUpdate();
        }

        private function tmSetState(s:int):void
        {
            if (_tmState == TM_FIGHT && s != TM_FIGHT && _farm) _farm.reset();
            if (_tmState != s)
            {
                logLine("[天命兽]" + tmStateNameByInt(_tmState) + " → " + tmStateNameByInt(s));
            }
            _tmState = s;
            _tmSince = getTimer();
            if (s == TM_FIGHT)
            {
                _tmStage = 1;
                _tmCharging = false;
                _tmChargeCount = 0;
                _tmEvalHandled = false;
                _tmRewardHandled = false;
                _tmPortalId = -1;
                _tmStageEnterAt = getTimer();
            }
            if (s == TM_OFF)
            {
                _tmMsg = "未运行（F2 开启）";
            }
        }

        private function tmStateNameByInt(s:int):String
        {
            switch (s)
            {
                case TM_PREP: return "准备";
                case TM_MAP: return "开地图";
                case TM_SELECT: return "选副本";
                case TM_ENTER: return "进本";
                case TM_LOADING: return "加载";
                case TM_FIGHT: return "战斗";
                case TM_EVALUATE: return "评价";
                case TM_REWARD: return "抽牌";
                case TM_EXIT: return "退出";
                case TM_GP: return "GP升级";
                case TM_RETRY: return "重试";
                case TM_CLOSE_POPUP: return "关弹窗";
            }
            return "未运行";
        }

        private function tmTick():void
        {
            // 无论 TM 是否开启，都周期性关闭断线重连等 BasicPrompt 弹窗
            if (tmConfirmBasicPrompt())
            {
                logLine("[天命兽] 已自动关闭 BasicPrompt 弹窗（断线重连/系统提示）");
            }
            if (!_tmOn)
            {
                return;
            }
            var now:int = getTimer();
            var inRoom:Boolean = zcIsInRoom();

            // 房间沿检测
            if (inRoom != _tmLastInRoom)
            {
                logLine("[天命兽] ◈ 天命 isInRoom=" + inRoom + (inRoom ? "（进房）" : "（离房）"));
                _tmLastInRoom = inRoom;
            }

            // 魂力解放会把 SoulModel.curShowSoul 切到备选槽（没带天命兽），
            // checkCanEnter 用它判断 →进本被"未携带天命兽"拦截、反复弹提示空转 → 每拍还原
            SoulSelectionFix.restore(def, logLine);

            // 任何状态下检测并关闭解放/魂力弹窗
            if (_tmState != TM_CLOSE_POPUP && _tmState != TM_GP)
            {
                if (tmCloseSoulPopups())
                {
                    logLine("[天命兽] 检测到武魂解放弹窗 → 已关闭");
                }
            }

            // 死亡复活面板（PanelSOS）处理：有复活币直接复活，无币判本场失败
            if (inRoom && tmHandleDeath(now))
            {
                return;
            }

            // 心跳
            if (now - _tmHeartbeat > 15000)
            {
                _tmHeartbeat = now;
                logLine("[天命兽] ♥ 天命心跳[" + tmStateNameByInt(_tmState) + "] inRoom=" + inRoom
                    + " 体力=" + tmVit() + "/" + tmMaxVit()
                    + " 能量=" + tmEnergy() + "/" + tmMaxEnergy()
                    + " 副本#" + (_tmDungeonIdx + 1) + "/" + Math.max(_tmDungeonList.length, 1)
                    + " 本副本=" + _tmDungeonClears + (_starOn ? "（持续循环）" : "/" + TM_CLEARS_PER_DUNGEON)
                    + " 关卡=" + _tmStage + " 完成=" + _tmRounds);
            }

            switch (_tmState)
            {
                case TM_PREP:
                    tmPrepTick(now, inRoom);
                    break;
                case TM_MAP:
                    tmMapTick(now);
                    break;
                case TM_SELECT:
                    tmSelectTick(now);
                    break;
                case TM_ENTER:
                    tmEnterTick(now, inRoom);
                    break;
                case TM_LOADING:
                    tmLoadingTick(now, inRoom);
                    break;
                case TM_FIGHT:
                    tmFightTick(now, inRoom);
                    break;
                case TM_EVALUATE:
                    tmEvaluateTick(now, inRoom);
                    break;
                case TM_REWARD:
                    tmRewardTick(now, inRoom);
                    break;
                case TM_EXIT:
                    tmExitTick(now, inRoom);
                    break;
                case TM_GP:
                    tmGpTick(now, inRoom);
                    break;
                case TM_RETRY:
                    if (now - _tmSince >= TM_RETRY_WAIT)
                    {
                        logLine("[天命兽] 天命重试等待结束");
                        tmSetState(TM_PREP);
                    }
                    break;
            }
        }

        // ===== PREP：体力/能量维护后进入地图 =====
        private function tmPrepTick(now:int, inRoom:Boolean):void
        {
            if (inRoom)
            {
                _tmMsg = "等待离开房间…";
                return;
            }
            if (now - _tmSince < TM_PREP_WAIT)
            {
                _tmMsg = "检查体力/能量…";
                return;
            }
            if (_starOn)
            {
                starPrepTick(now);
                return;
            }
            // 能量满 → GP升级（优先，升级完回来继续）；菜单可关闭
            if (_tmUseSoulUpgrade && tmEnergy() >= tmMaxEnergy() && tmMaxEnergy() > 0)
            {
                // 检查是否有可升级的武魂，没有则跳过GP直接进副本
                if (tmFindBackupSoulToUpgrade() > 0)
                {
                    logLine("[天命兽] 能量已满（" + tmEnergy() + "/" + tmMaxEnergy() + "）→ GP升级备选武魂");
                    tmSetState(TM_GP);
                    return;
                }
                else
                {
                    logLine("[天命兽] 能量已满但无可升级武魂 → 跳过GP直接进副本");
                }
            }
            // 体力不足 → 吃活力果（菜单可关闭）
            if (_tmUseFruit && tmVit() < TM_VIT_MIN && now - _tmVitUsedAt > 8000)
            {
                if (tmUseVitalityFruit())
                {
                    _tmVitUsedAt = now;
                    _tmMsg = "已使用活力果，等待恢复…";
                    return;
                }
                else if (tmVit() <= 0)
                {
                    tmStop("体力为0且找不到活力果，请手动补充");
                    return;
                }
            }
            else if (!_tmUseFruit && tmVit() <= 0)
            {
                tmStop("体力为0（未勾选吃活力果），请手动补充");
                return;
            }
            // 打开天命兽地图
            if (tmOpenBeastMap())
            {
                logLine("[天命兽] 已请求打开天命兽地图");
                tmSetState(TM_MAP);
            }
            else
            {
                logLine("[天命兽] 打开天命兽地图失败 → 重试");
                tmSetState(TM_RETRY);
            }
        }

        private function starPrepTick(now:int):void
        {
            try
            {
                var model:* = dailyInstance("data.Adventure.AdventureModel");
                var rc:* = dailyInstance("control.room.RoomControl");
                var ad:*;
                if (_tmDungeonList.length == 0)
                {
                    var canEnter:Function = function(item:*):Boolean
                    {
                        return item["resetEnabled"]() && rc["checkTime"](int(item["id"]))
                            && rc["checkLevelEnough"](int(item["id"]), false)
                            && rc["checkGPEnough"](int(item["id"])) && rc["checkCanEnter"](int(item["id"]));
                    };
                    if (DungeonScanCache.holdsStar(model))
                    {
                        var cachedAd:* = model["getDataById"](int(DungeonScanCache.starId()));
                        if (cachedAd && StarSoulDungeon.isTarget(cachedAd) && canEnter(cachedAd))
                        {
                            ad = cachedAd;
                            logLine("[星魂石] 复用缓存远航副本 id=" + ad["id"] + " 名称=" + StarSoulDungeon.label(ad));
                        }
                        else DungeonScanCache.clearStar();
                    }
                    if (!ad)
                    {
                        ad = StarSoulDungeon.find(model["getTeamListByType"](2), model, canEnter, logLine);
                        if (ad) DungeonScanCache.putStar(int(ad["id"]), StarSoulDungeon.label(ad));
                    }
                    if (!ad) { tmStop("未找到可进入的副本 Code=160121，请检查解锁/等级/开放条件"); return; }
                    _tmDungeonList = [int(ad["id"])];
                    _tmDungeonNames = [StarSoulDungeon.label(ad)];
                    logLine("[星魂石] 锁定远航副本 id=" + ad["id"] + " 区域=" + ad["title"] + " 名称=" + ad["passName"]);
                }
                _tmDungeonIdx = 0;
                var id:int = int(_tmDungeonList[0]);
                ad = model["getDataById"](id);
                if (!ad || !ad["resetEnabled"]() || !rc["checkTime"](id)
                    || !rc["checkLevelEnough"](id, false) || !rc["checkGPEnough"](id) || !rc["checkCanEnter"](id))
                {
                    tmStop("争夺元神（下）当前不可进入或次数已用完");
                    return;
                }
                var required:int = Math.max(0, int(ad["vit"]));
                if (tmVit() < required)
                {
                    if (!_tmUseFruit)
                    {
                        tmStop("活力不足（未勾选吃活力果），请手动补充");
                        return;
                    }
                    if (now - _tmVitUsedAt < 8000) { _tmMsg = "等待活力恢复…"; return; }
                    if (_starVitalityTries >= 3 || !tmUseVitalityFruit())
                    {
                        tmStop("活力不足或未确认恢复，请手动补充");
                        return;
                    }
                    _starVitalityTries++;
                    _tmVitUsedAt = now;
                    _tmMsg = "已请求补充活力，等待恢复…";
                    return;
                }
                _starVitalityTries = 0;
                    _tmMsg = "准备" + _tmDungeonNames[_tmDungeonIdx];
                tmSetState(TM_SELECT);
            }
            catch (err:Error) { tmStop("星魂石副本准备异常：" + err.message); }
        }

        // ===== MAP：等地图数据加载，发现剧情副本列表 =====
        private function tmMapTick(now:int):void
        {
            if (now - _tmSince < TM_MAP_WAIT)
            {
                _tmMsg = "等待天命兽地图数据…";
                return;
            }
            if (!_tmDiscoverTried || _tmDungeonList.length == 0)
            {
                _tmDiscoverTried = true;
                tmDiscoverDungeons();
            }
            if (_tmDungeonList.length > 0)
            {
                logLine("[天命兽] 发现 " + _tmDungeonList.length + " 个剧情副本：" + _tmDungeonList.join(","));
                if (_tmDungeonIdx >= _tmDungeonList.length)
                {
                    _tmDungeonIdx = 0;
                }
                tmSetState(TM_SELECT);
            }
            else
            {
                logLine("[天命兽] 未能从地图数据发现剧情副本，尝试直接进入兜底列表");
                // 兜底：常见天命兽剧情id模式（100001,100011...或按图点）
                if (_tmDungeonList.length == 0)
                {
                    _tmDungeonList = tmFallbackDungeonList();
                }
                if (_tmDungeonList.length > 0)
                {
                    logLine("[天命兽] 兜底副本列表：" + _tmDungeonList.join(","));
                    tmSetState(TM_SELECT);
                }
                else
                {
                    tmStop("无法获取天命兽剧情副本列表");
                }
            }
        }

        // ===== SELECT：取出下一个待刷的剧情副本id =====
        private function tmSelectTick(now:int):void
        {
            if (now - _tmSince < TM_SELECT_WAIT)
            {
                _tmMsg = "选择剧情副本 " + (_tmDungeonIdx + 1) + "/" + _tmDungeonList.length;
                return;
            }
            if (_tmDungeonList.length == 0)
            {
                tmStop("副本列表为空");
                return;
            }
            // 轮完一圈，重置索引继续循环
            if (_tmDungeonIdx >= _tmDungeonList.length)
            {
                _tmDungeonIdx = 0;
                logLine("[天命兽] ══ 所有剧情副本已刷完一轮，重新开始 ══");
            }
            var passId:int = int(_tmDungeonList[_tmDungeonIdx]);
            logLine("[天命兽] 准备进入剧情副本 #" + (_tmDungeonIdx + 1) + "/" + _tmDungeonList.length
                + " id=" + passId);
            // 取消体验剧情（勾选框=看剧情；我们要 unchecked → catchLookBattleStory=1）
            tmUncheckStory();
            _tmEnterAttempts = 0;
            // _tmEnterFails 不在此重置——只有成功进本或换副本时才清零，
            // 这样同一副本反复超时/被拒时能累计到 2 次后跳过
            tmSetState(TM_ENTER);
        }

        // ===== ENTER：建房并进本 =====
        private function tmEnterTick(now:int, inRoom:Boolean):void
        {
            if (inRoom)
            {
                logLine("[天命兽] ✓ 已进入房间/副本场景");
                _tmEnterFails = 0;
                tmSetState(TM_LOADING);
                return;
            }
            if (now - _tmSince < 300)
            {
                return;
            }
            var passId:int = int(_tmDungeonList[_tmDungeonIdx]);
            if (_tmEnterAttempts == 0)
            {
                _tmEnterAttempts = 1;
                // 先建房（requestAccessToOnePass 内部 requestCreatRoom）
                try
                {
                    var rc:* = def("control.room.RoomControl");
                    if (rc)
                    {
                        rc["getInstance"]()["requestAccessToOnePass"](passId);
                        logLine("[天命兽] 已发 requestAccessToOnePass(" + passId + ")");
                    }
                }
                catch (err:Error)
                {
                    logLine("[天命兽] requestAccessToOnePass 异常：" + err.message);
                }
            }
            else if (_tmEnterAttempts == 1 && now - _tmSince > 2500)
            {
                // 2.5秒后尝试直接进本（有些模式建房后需再 requestEnterPass）
                _tmEnterAttempts = 2;
                try
                {
                    var rc2:* = def("control.room.RoomControl");
                    if (rc2)
                    {
                        rc2["getInstance"]()["requestEnterPass"](passId);
                        logLine("[天命兽] 已发 requestEnterPass(" + passId + ")");
                    }
                }
                catch (err2:Error)
                {
                    logLine("[天命兽] requestEnterPass 异常：" + err2.message);
                }
            }
            // 期间可能弹出系统提示（天命兽等级不够等）→ 点确定继续 requestCreatRoom
            if (now - _tmSince > 3500 && tmConfirmBasicPrompt())
            {
                logLine("[天命兽] ✓ 已点掉系统提示弹窗（确定继续）→ 等待进本");
                _tmSince = now;
                return;
            }
            if (now - _tmSince > TM_ENTER_WAIT)
            {
                _tmEnterFails++;
                if (_tmEnterFails >= 2)
                {
                    if (_starOn) { tmStop("争夺元神（下）连续两次进本失败"); return; }
                    // 服务器持续拒绝（天命兽等级不够等）→ 跳过此副本
                    logLine("[天命兽] ✗ 进本被拒（" + _tmEnterFails + "次）→ 跳过副本 #" + (_tmDungeonIdx + 1));
                    tmCloseSoulPopups();
                    _tmEnterFails = 0;
                    _tmDungeonClears = 0;
                    _tmDungeonIdx++;
                    if (_tmDungeonIdx >= _tmDungeonList.length)
                    {
                        _tmDungeonIdx = 0;
                        logLine("[天命兽] ══ 所有剧情副本已尝试一轮（部分跳过），重新开始 ══");
                    }
                    tmSetState(TM_PREP);
                }
                else
                {
                    logLine("[天命兽] ✗ 进本超时（attempts=" + _tmEnterAttempts + "）→ 关弹窗重试");
                    tmCloseSoulPopups();
                    tmSetState(TM_RETRY);
                }
            }
        }

        // ===== LOADING：等场景加载完成（isInRoom=true 且加载UI消失）=====
        private function tmLoadingTick(now:int, inRoom:Boolean):void
        {
            if (!inRoom)
            {
                // 还没进房间就掉了
                if (now - _tmSince > 5000)
                {
                    logLine("[天命兽] ✗ 加载中失去房间 → 重试");
                    tmSetState(TM_RETRY);
                }
                return;
            }
            // 使用真实加载状态代替本地固定 3 秒等待；按键由战斗核心再次检查。
            var loading:* = def("ui.loading.FightLoadingControl");
            if (!loading || loading["getInstance"]()["checkLoadingComplete"]())
            {
                logLine("[天命兽] ✓ 场景加载完成，进入战斗；托管=" + aiModeName());
                tmSetState(TM_FIGHT);
                return;
            }
            if (now - _tmSince > TM_LOADING_TIMEOUT)
            {
                logLine("[天命兽] ✗ 场景加载超时 → 强制退出重试");
                tmLeave();
                tmSetState(TM_RETRY);
            }
        }

        // ===== FIGHT：蓄力I技能 + CD期间跑位 + 走向传送门 =====
        private function tmFightTick(now:int, inRoom:Boolean):void
        {
            // 离开房间 = 本副本结束（可能直接退出或进结算）
            if (!inRoom)
            {
                logLine("[天命兽] ★ 副本战斗结束（离开房间）→ 尝试处理结算");
                tmReleaseMove();
                tmSetState(TM_EVALUATE);
                return;
            }
            if (now - _tmSince > TM_FIGHT_TIMEOUT)
            {
                logLine("[天命兽] ✗ 战斗超时(" + (TM_FIGHT_TIMEOUT / 1000) + "s) → 强制退出");
                tmLeave();
                tmSetState(TM_EVALUATE);
                return;
            }
            // 持续关解放弹窗
            tmCloseSoulPopups();
            // 检测是否出现了评价/抽牌面板（提前进入结算流程）
            if (tmFindEvaluatePanel() != null)
            {
                logLine("[天命兽] 检测到评价面板 → 进入结算流程");
                tmReleaseMove();
                tmSetState(TM_EVALUATE);
                return;
            }
            if (tmFindRewardPanel() != null)
            {
                logLine("[天命兽] 检测到抽牌面板 → 进入抽牌流程");
                tmReleaseMove();
                tmSetState(TM_REWARD);
                return;
            }
            // 技能逻辑
            tmSkillTick(now);
            // 传送门方向由 FarmFight 统一仲裁（优先级：释放技能 > 传送门 > 攻击 > 躲避 > 跟踪）
        }

        // F1/F2/F4 统一的刷图战斗入口：把节拍交给 FarmFight（异步感知 + 优先级仲裁）
        private function tmSkillTick(now:int):void
        {
            var f:FarmFight = farm();
            if (aiOwnsCombat())
            {
                // F11 开启 AI 托管：本地完全让位，由 aiTick 每 100ms 驱动模型
                f.standby("AI托管战斗");
                aiScriptWatch(_starOn ? "F4 星魂石" : "F2 天命兽", now, f.nearest);
                return;
            }
            f.kick(now, _tmPortalId, _tmPortalFrom28724);
            _tmCharging = f.charging;
        }

        // 找最近存活敌方怪物；返回 {id,x,y,dist} 或 null。
        // 找最近存活敌方目标：不同阵营的怪 / 玩家 / 可打烂的障碍都算
        private function tmNearestMonster():Object
        {
            var f:FarmFight = farm();
            f.refreshTargets();
            return f.nearest;
        }

        private var _tmRunDir:int = -1;
        private var _tmRunUntil:int = 0;
        private var _tmPortalMoveMap:int = -1;

        private function tmPortalMoveFrame(e:Event):void
        {
            var gd:* = def("data.GameData");
            var me:* = gd ? gd["me"] : null;
            if (!_tmOn || !me || Number(me["HP"]) <= 0
                || int(me["mapID"]) != _tmPortalMoveMap || _tmPortalId < 0 || getTimer() >= _tmRunUntil)
                tmReleaseMove();
        }

        private function tmReleaseMove():void
        {
            removeEventListener(Event.ENTER_FRAME, tmPortalMoveFrame);
            try
            {
                var kc:* = def("control.KeyControl");
                if (!kc)
                {
                    return;
                }
                kc["doKeyUp"](int(kc["gMoveUpCode"]));
                kc["doKeyUp"](int(kc["gMoveDownCode"]));
                kc["doKeyUp"](int(kc["gMoveLeftCode"]));
                kc["doKeyUp"](int(kc["gMoveRightCode"]));
            }
            catch (err:Error)
            {
            }
            _tmRunDir = -1;
        }

        // 28724 showTransport：int transportId（关卡打完后服务器推传送门）
        private function onShowTransport(b:*):void
        {
            try
            {
                var peek:Array = zcPeek(b, 1);
                var tid:int = int(peek[0]);
                if (tid > 0)
                {
                    _tmPortalId = tid;
                    _tmPortalAt = getTimer();
                    _tmPortalFrom28724 = true;
                    // 取消蓄力，松开I键，立即去传送门
                    if (_tmCharging && !farm().usesSoulStrategy)
                    {
                        try
                        {
                            var kcI:* = def("control.KeyControl");
                            if (kcI)
                            {
                                kcI["doKeyUp"](int(kcI["gAttack_2Code"]) > 0 ? int(kcI["gAttack_2Code"]) : 73);
                            }
                        }
                        catch (errK:Error)
                        {
                        }
                        _tmCharging = false;
                    }
                    tmReleaseMove();
                    logLine("[天命兽] ◀ 28724 传送门出现 id=" + tid + " → 开始走向传送门");
                }
            }
            catch (err:Error)
            {
                logLine("[天命兽] 28724 解析失败：" + err.message);
            }
        }

        // 793 ntfTeleport：切图（进入下一层/离开副本）
        private function onNtfTeleport(b:*):void
        {
            try
            {
                var peek:Array = zcPeek(b, 1);
                var newMap:int = int(peek[0]);
                logLine("[天命兽] ◀ 793 切图 mapId=" + newMap);
                _tmPortalId = -1;
                _tmPortalFrom28724 = false;
                _tmStage++;
                _tmStageEnterAt = getTimer();
                if (_farm) _farm.roomChanged();
                logLine("[天命兽] → 进入关卡 " + _tmStage);
            }
            catch (err:Error)
            {
                logLine("[天命兽] 793 解析失败：" + err.message);
            }
        }

        // ===== EVALUATE：评价面板点击快进 =====
        private function tmEvaluateTick(now:int, inRoom:Boolean):void
        {
            // 尝试点评价面板任意处快进
            if (!_tmEvalHandled)
            {
                var ep:* = tmFindEvaluatePanel();
                if (ep)
                {
                    // 参考 DailySettlement：clickToQuickEnd 是 private，
                    // 通过 panel.getChildAt(0) 的内容对象派发点击来快进
                    var container:DisplayObjectContainer = ep as DisplayObjectContainer;
                    if (container && container.numChildren > 0)
                    {
                        var content:DisplayObject = container.getChildAt(0);
                        for (var i:int = 0; i < 5; i++)
                        {
                            content.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true));
                        }
                        _tmEvalHandled = true;
                        logLine("[天命兽] ✓ 已快进队伍评价动画");
                    }
                    else
                    {
                        // 兜底：尝试直接调用 clickToQuickEnd
                        try
                        {
                            ep["clickToQuickEnd"]();
                            _tmEvalHandled = true;
                            logLine("[天命兽] ✓ 已点击评价面板快进");
                        }
                        catch (err:Error)
                        {
                            ep.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true));
                            _tmEvalHandled = true;
                            logLine("[天命兽] ✓ 已对评价面板派发点击快进");
                        }
                    }
                }
            }
            // 检查其他评价面板
            if (!_tmEvalHandled)
            {
                var ep2:* = dailyPanel("ui.evaluate.EvaluatePanel");
                if (ep2)
                {
                    try { ep2["toEnd"](); ep2["onKeyDown"](74); } catch (e:Error) {}
                    _tmEvalHandled = true;
                    logLine("[天命兽] ✓ 已快进 EvaluatePanel");
                }
                else
                {
                    var ep3:* = dailyPanel("ui.room.prepareFight.PrepareFightEvaluatePanel");
                    if (ep3)
                    {
                        var success:* = zcFindChildByName(ep3 as DisplayObjectContainer, "fla_mcSuccess");
                        if (success) success.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true));
                        _tmEvalHandled = true;
                        logLine("[天命兽] ✓ 已快进 PrepareFightEvaluatePanel");
                    }
                }
            }
            // 出现抽牌面板 → 转 REWARD
            if (tmFindRewardPanel() != null)
            {
                tmSetState(TM_REWARD);
                return;
            }
            // 已离开房间且无评价/抽牌 → 直接算完成
            if (!inRoom && now - _tmSince > 3000)
            {
                if (!_tmRewardHandled && tmFindRewardPanel() == null)
                {
                    // 可能没奖励直接退出了
                    logLine("[天命兽] 离开房间且无抽牌面板 → 本轮完成");
                    tmFinishRound();
                    return;
                }
            }
            if (now - _tmSince > TM_EVALUATE_WAIT)
            {
                logLine("[天命兽] 评价等待超时 → 检查抽牌/退出");
                if (tmFindRewardPanel() != null)
                {
                    tmSetState(TM_REWARD);
                }
                else if (!inRoom)
                {
                    tmFinishRound();
                }
                else
                {
                    // 还在房间里，强制退出
                    tmLeave();
                    tmSetState(TM_EXIT);
                }
            }
        }

        // ===== REWARD：自动选第一张牌 + 确定 =====
        private function tmRewardTick(now:int, inRoom:Boolean):void
        {
            var rp:* = tmFindRewardPanel();
            if (!rp)
            {
                // 面板消失了
                if (now - _tmSince > 2000)
                {
                    logLine("[天命兽] 抽牌面板已消失 → 退出副本");
                    tmSetState(TM_EXIT);
                }
                return;
            }
            // 第一步：点第一张卡（RewardItem1）
            if (!_tmRewardHandled)
            {
                var card:* = tmFindRewardCard(rp);
                if (card)
                {
                    try
                    {
                        card.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true, false, 0, 0, null, false, false, false, false, 1));
                        _tmRewardHandled = true;
                        logLine("[天命兽] ✓ 已点击第一张卡牌");
                        _tmSince = getTimer(); // 重置等待（等确定按钮出现）
                        return;
                    }
                    catch (err:Error)
                    {
                        logLine("[天命兽] 点击卡牌异常：" + err.message);
                    }
                }
            }
            // 第二步：确定按钮出现后点击（剧情模式翻牌后5秒出现）
            if (_tmRewardHandled)
            {
                var btn:* = zcFindChildByName(rp as DisplayObjectContainer, "fla_btnConfirm");
                if (!btn)
                {
                    // 也尝试在 RewardControl 上派发 CLICK_CONFIRM
                    try
                    {
                        var rc:* = def("ui.newReward.RewardControl");
                        if (rc)
                        {
                            // 等倒计时到
                            if (now - _tmSince > 5500)
                            {
                                rc["getInstance"]()["dispatchEvent"](new Event("CLICK_CONFIRM"));
                                logLine("[天命兽] ✓ 已派发 CLICK_CONFIRM");
                                tmSetState(TM_EXIT);
                                return;
                            }
                        }
                    }
                    catch (e2:Error)
                    {
                    }
                }
                else
                {
                    try
                    {
                        btn.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true, false, 0, 0, null, false, false, false, false, 1));
                        logLine("[天命兽] ✓ 已点击确定按钮");
                        tmSetState(TM_EXIT);
                        return;
                    }
                    catch (e3:Error)
                    {
                    }
                }
            }
            if (now - _tmSince > TM_REWARD_WAIT)
            {
                logLine("[天命兽] ✗ 抽牌超时 → 强制退出");
                tmSetState(TM_EXIT);
            }
        }

        // ===== EXIT：退出副本 =====
        private function tmExitTick(now:int, inRoom:Boolean):void
        {
            if (!inRoom)
            {
                tmFinishRound();
                return;
            }
            if (now - _tmSince > 1500)
            {
                tmLeave();
            }
            if (now - _tmSince > TM_EXIT_WAIT)
            {
                if (_starOn) { tmStop("争夺元神（下）退出超时，请手动退出当前副本"); return; }
                logLine("[天命兽] 退出副本等待超时 → 完成本轮");
                tmFinishRound();
            }
        }

        // 一轮完成：同副本计数，刷满10次才切换下一个
        private function tmFinishRound():void
        {
            _tmRounds++;
            _tmDungeonClears++;
            if (_tmMaxRounds > 0 && _tmRounds >= _tmMaxRounds)
            {
                tmStop("已完成指定次数 " + _tmRounds + " 次");
                return;
            }
            if (_starOn)
            {
                // 2026-10-25 用户要求：7种星魂碎片（地水火风暗雷冰）都达到9999上限时停止刷图
                if (tmCheckStarStoneMax())
                {
                    tmStop("7种星魂碎片均已达到9999上限");
                    return;
                }
                _tmDungeonIdx = 0;
                _tmEnterFails = 0;
                logLine("[星魂石] 完成第 " + _tmRounds + " 轮，继续" + _tmDungeonNames[_tmDungeonIdx]);
                tmReleaseMove();
                tmSetState(TM_PREP);
                return;
            }
            if (_tmDungeonClears >= TM_CLEARS_PER_DUNGEON)
            {
                var doneId:String = _tmDungeonList.length > 0 ? String(_tmDungeonList[_tmDungeonIdx]) : "?";
                logLine("[天命兽] ═══ 副本 id=" + doneId + " 已刷满 " + TM_CLEARS_PER_DUNGEON
                    + " 次 → 切换下一个 ═══");
                _tmDungeonClears = 0;
                _tmDungeonIdx++;
                _tmEnterFails = 0;
            }
            else
            {
                logLine("[天命兽] ═══ 第 " + _tmRounds + " 次完成（当前副本 "
                    + _tmDungeonClears + "/" + TM_CLEARS_PER_DUNGEON + " 次）═══");
            }
            tmReleaseMove();
            tmSetState(TM_PREP);
        }

        // 检查7种星魂碎片（地水火风暗雷冰）是否都达到9999上限
        // 源码：OrbmentModule.as:65 STONE_LIMIT_NAME=["无","地","水","火","风","暗","电","冰",...]
        //       OrbmentModule.as:193 getStoneCountByType(type):int
        //       OrbmentModule.as:363 上限9999
        private function tmCheckStarStoneMax():Boolean
        {
            var om:* = null;
            var inst:* = null;
            var counts:Array = [];
            var t:int = 1;
            var c:int = 0;
            om = def("func.orbment.OrbmentModule");
            if (!om) return false;
            inst = om["getInstance"]();
            if (!inst) return false;
            while (t <= 7)
            {
                c = int(inst["getStoneCountByType"](t));
                counts.push(c);
                if (c < 9999) return false;
                t++;
            }
            logLine("[星魂石] ★ 7种碎片均达上限：" + counts.join(",") + " ✓");
            return true;
        }

        // ===== GP升级：能量满时升级备选武魂 =====
        private function tmGpTick(now:int, inRoom:Boolean):void
        {
            if (inRoom)
            {
                _tmMsg = "GP升级需离开副本，等待…";
                return;
            }
            // 关闭解放弹窗
            if (tmCloseSoulPopups())
            {
                logLine("[天命兽] GP升级中关闭解放弹窗");
            }
            switch (_tmGpStep)
            {
                case GP_FIND:
                    _tmGpSlot = tmFindBackupSoulToUpgrade();
                    if (_tmGpSlot <= 0)
                    {
                        logLine("[天命兽] 没有可升级的备选武魂（都满级或没备选）");
                        tmSetState(TM_PREP);
                        return;
                    }
                    logLine("[天命兽] GP升级目标：备选槽 " + _tmGpSlot
                        + "（Lv" + tmSoulLevel(_tmGpSlot) + "）能量=" + tmEnergy());
                    _tmGpStep = GP_FEED;
                    _tmSince = now;
                    break;
                case GP_FEED:
                    // 直接发喂养协议：把当前能量全部喂给该武魂（服务器按需扣）
                    var energy:int = tmEnergy();
                    if (energy <= 0)
                    {
                        logLine("[天命兽] 能量已用完");
                        _tmGpStep = GP_FIND;
                        tmSetState(TM_PREP);
                        return;
                    }
                    tmFeedSoul(_tmGpSlot, energy);
                    logLine("[天命兽] 已发 feedSoul slot=" + _tmGpSlot + " exp=" + energy);
                    _tmGpStep = GP_WAIT;
                    _tmSince = now;
                    break;
                case GP_WAIT:
                    if (now - _tmSince < TM_GP_WAIT)
                    {
                        _tmMsg = "等待升级回包…";
                        return;
                    }
                    // 检查是否满级 → 封印并换新
                    var lv:int = tmSoulLevel(_tmGpSlot);
                    if (lv >= TM_SOUL_MAX)
                    {
                        logLine("[天命兽] 槽 " + _tmGpSlot + " 已满级" + TM_SOUL_MAX + " → 封印并换新武魂");
                        _tmGpStep = GP_SEAL;
                        _tmSince = now;
                        return;
                    }
                    // 能量还有且没满级 → 继续喂
                    if (tmEnergy() > 0 && lv > 0)
                    {
                        _tmGpStep = GP_FEED;
                        return;
                    }
                    // 没能量或槽空了
                    _tmGpStep = GP_FIND;
                    if (tmEnergy() <= 0)
                    {
                        logLine("[天命兽] 能量用完，GP升级结束");
                        tmSetState(TM_PREP);
                    }
                    break;
                case GP_SEAL:
                    tmSealSoul(_tmGpSlot);
                    logLine("[天命兽] 已发 sealSoul slot=" + _tmGpSlot);
                    _tmGpStep = GP_WAIT_SEAL;
                    _tmSince = now;
                    break;
                case GP_WAIT_SEAL:
                    if (now - _tmSince < 3000)
                    {
                        return;
                    }
                    // 2026-10-25 用户要求：删除背包查找武魂逻辑，不装备新武魂
                    // 直接回到 GP_FIND 检查备战席上是否还有可升级的武魂
                    logLine("[天命兽] 武魂已封印，检查备战席是否有更多可升级武魂");
                    _tmGpStep = GP_FIND;
                    _tmSince = now;
                    break;
            }
        }

        // GP 子步骤
        private static const GP_FIND:int = 0;
        private static const GP_FEED:int = 1;
        private static const GP_WAIT:int = 2;
        private static const GP_SEAL:int = 3;
        private static const GP_WAIT_SEAL:int = 4;
        private var _tmGpStep:int = GP_FIND;

        // ===== 天命兽辅助函数 =====
        private function tmInstallHooks():void
        {
            if (_tmHooked)
            {
                return;
            }
            logLine("[天命兽] 天命兽钩子：28724=" + hookProto(28724, onShowTransport)
                + " 793=" + hookProto(793, onNtfTeleport)
                + " 5451=预留(冒险结束)");
            _tmHooked = true;
        }

        private function tmOpenBeastMap():Boolean
        {
            try
            {
                var bc:* = def("newFunc.beastWordMap.BeastWorldControl");
                if (bc)
                {
                    bc["getInstance"]()["openPanel"]();
                    return true;
                }
                // 兜底：AdventureMapContorl
                var amc:* = def("ui.adventure.AdventureMapContorl");
                if (amc)
                {
                    amc["getInstance"]()["openPanel"]();
                    return true;
                }
            }
            catch (err:Error)
            {
                logLine("[天命兽] 开天命兽图异常：" + err.message);
            }
            return false;
        }

        // 从硬编码列表发现天命兽剧情副本id（dungeon-list.txt 已写入代码）
        private function tmDiscoverDungeons():void
        {
            // 直接使用硬编码的副本列表，无需运行时通过 API 读取
            _tmDungeonList = TM_DUNGEON_IDS.concat();
            _tmDungeonNames = TM_DUNGEON_NAMES.concat();
            _tmDungeonInfoList = [];
            for (var i:int = 0; i < _tmDungeonList.length; i++)
            {
                var pid:int = int(_tmDungeonList[i]);
                var name:String = String(_tmDungeonNames[i]);
                var groupId:int = i < TM_DUNGEON_GROUPS.length ? int(TM_DUNGEON_GROUPS[i]) : 0;
                var infoStr:String = "id=" + pid + " group=" + groupId + " 名称=" + name;
                _tmDungeonInfoList.push(infoStr);
            }
            logLine("[天命兽] 使用硬编码副本列表共 " + _tmDungeonList.length + " 个：" + _tmDungeonList.join(","));
            // 菜单"指定副本"：0=全部，否则只刷选中的那一个
            if (_tmSelectedDungeon > 0)
            {
                var sel:int = TM_DUNGEON_IDS.indexOf(_tmSelectedDungeon);
                if (sel >= 0)
                {
                    _tmDungeonList = [int(TM_DUNGEON_IDS[sel])];
                    _tmDungeonNames = [String(TM_DUNGEON_NAMES[sel])];
                    logLine("[天命兽] 指定副本：" + _tmDungeonNames[0]);
                }
                else
                {
                    logLine("[天命兽] 指定副本 id=" + _tmSelectedDungeon + " 不在列表，改刷全部");
                }
            }
        }

        // 兜底副本id列表（天命兽剧情常见段，运行时会用真实数据覆盖）
        private function tmFallbackDungeonList():Array
        {
            // 从 BeastWorldMapPanel 上的图点按钮反推
            var result:Array = [];
            try
            {
                var cls:* = def("newFunc.beastWordMap.BeastWorldMapPanel");
                if (!cls || !stage)
                {
                    return result;
                }
                var panel:* = zcFindChild(stage, cls);
                if (!panel)
                {
                    return result;
                }
                // mapPointVec 是 Vector.<F_button>，public
                var vec:* = panel["mapPointVec"];
                if (!vec)
                {
                    return result;
                }
                var n:int = int(vec["length"]);
                logLine("[天命兽] 从地图面板读到 " + n + " 个图点按钮");
                // 点击每个图点尝试触发 AdventureList，从中提取剧情id 太复杂；
                // 这里改为：用AdventureModel.forceSetTarget 后的curTarget
            }
            catch (err:Error)
            {
            }
            return result;
        }

        private function tmUncheckStory():void
        {
            try
            {
                var cd:* = def("cookie.CacheData");
                if (cd)
                {
                    var inst:* = cd["getInstance"]();
                    var cur:int = int(inst["catchLookBattleStory"]);
                    if (cur != 1)
                    {
                        inst["catchLookBattleStory"] = 1;
                        logLine("[天命兽] 已取消体验剧情勾选（catchLookBattleStory 0→1）");
                    }
                }
            }
            catch (err:Error)
            {
            }
        }

        private function tmLeave():void
        {
            try
            {
                var send:* = def("net.protocol.map.Send");
                if (send)
                {
                    send["leaveInstance"](1);
                    logLine("[天命兽] 已发 leaveInstance(1) 退出副本");
                }
            }
            catch (err:Error)
            {
                logLine("[天命兽] 退出副本失败：" + err.message);
            }
        }

        // 死亡处理：PanelSOS 复活面板在舞台上时 →
        // 有复活币(道具subtype 14023)点「复活」按钮；没有则本场副本判失败并跳到下一个
        // 返回 true 表示本 tick 正在处理死亡（跳过其余战斗逻辑）
        private function tmHandleDeath(now:int):Boolean
        {
            try
            {
                var apc:* = def("control.pass.alive.AlivePanelControl");
                if (!apc)
                {
                    return false;
                }
                var panel:* = apc["getInstance"]()["sosPanel"];
                if (!panel || !Boolean(panel["isPopUp"]))
                {
                    _tmReviveClicked = false;
                    return false;
                }
                var dbc:* = def("control.data.DataBackpackControl");
                var coins:int = dbc ? int(dbc["getInstance"]()["getCountBySubType"](14023)) : 0;
                if (coins <= 0)
                {
                    if (_starOn)
                    {
                        tmReleaseMove();
                        tmLeave();
                        tmStop("死亡且无复活币，已停止星魂石循环");
                        return true;
                    }
                    // 无复活币 → 本场副本失败：退出并跳过该副本
                    logLine("[天命兽] ✗ 死亡且无复活币 → 本场副本失败，退出并跳过副本 #"
                        + (_tmDungeonIdx + 1) + "/" + Math.max(_tmDungeonList.length, 1));
                    _tmReviveClicked = false;
                    _tmDungeonClears = 0;
                    _tmDungeonIdx++;
                    if (_tmDungeonIdx >= _tmDungeonList.length)
                    {
                        _tmDungeonIdx = 0;
                        logLine("[天命兽] ══ 所有剧情副本已尝试一轮，重新开始 ══");
                    }
                    tmReleaseMove();
                    tmLeave();
                    tmSetState(TM_PREP);
                    return true;
                }
                if (_tmReviveClicked && now - _tmReviveAt < 5000)
                {
                    return true; // 已点复活，等服务器回包（回包会关面板）
                }
                var btn:* = zcFindChildByName(panel as DisplayObjectContainer, "fla_btnMoneyAlive");
                if (!btn)
                {
                    return true; // 面板资源未就绪，下个tick再试
                }
                btn.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true, false, 0, 0, null, false, false, false, false, 1));
                _tmReviveClicked = true;
                _tmReviveAt = now;
                logLine("[天命兽] 死亡 → 使用复活币复活（剩 " + coins + " 枚）");
                return true;
            }
            catch (err:Error)
            {
                logLine("[天命兽] 死亡处理异常：" + err.message);
            }
            return false;
        }

        private function tmFindEvaluatePanel():*
        {
            try
            {
                var cls:* = def("ui.evaluate.TeamEvaluatePanel");
                if (!cls || !stage)
                {
                    return null;
                }
                return zcFindChild(stage, cls);
            }
            catch (err:Error)
            {
            }
            return null;
        }

        private function tmFindRewardPanel():*
        {
            try
            {
                var cls:* = def("ui.newReward.RewardPanel");
                if (!cls || !stage)
                {
                    return null;
                }
                return zcFindChild(stage, cls);
            }
            catch (err:Error)
            {
            }
            return null;
        }

        // 在 RewardPanel 里找第一张可点的卡（RewardItem1 或 fla_item*）
        private function tmFindRewardCard(panel:*):*
        {
            try
            {
                // 方式1：RewardItem1 实例
                var cls:* = def("ui.newReward.RewardItem1");
                if (cls)
                {
                    var item:* = zcFindChild(panel as DisplayObjectContainer, cls);
                    if (item)
                    {
                        return item;
                    }
                }
                // 方式2：按名字 fla_item0 / fla_item1 ...
                for (var i:int = 0; i < 8; i++)
                {
                    var byName:* = zcFindChildByName(panel as DisplayObjectContainer, "fla_item" + i);
                    if (byName)
                    {
                        return byName;
                    }
                    byName = zcFindChildByName(panel as DisplayObjectContainer, "fla_mcItem" + i);
                    if (byName)
                    {
                        return byName;
                    }
                }
                // 方式3：RewardItem 基类
                var cls2:* = def("ui.newReward.RewardItem");
                if (cls2)
                {
                    return zcFindChild(panel as DisplayObjectContainer, cls2);
                }
            }
            catch (err:Error)
            {
            }
            return null;
        }

        // 关闭武魂解放/魂力弹窗
        // 找 BasicPrompt（通用系统提示，如天命兽等级不够）并点 YES/OK（触发 onGo → requestCreatRoom）
        private function tmConfirmBasicPrompt():Boolean
        {
            try
            {
                var bpClass:* = def("ui.prompt.BasicPrompt");
                if (!bpClass || !stage)
                {
                    return false;
                }
                var p:* = zcFindChild(stage, bpClass);
                if (!p)
                {
                    return false;
                }
                // YES 按钮 name="YES"（确定），优先点它；没有则点 OK
                var btn:DisplayObject = zcFindChildByName(p as DisplayObjectContainer, "YES");
                if (!btn)
                {
                    btn = zcFindChildByName(p as DisplayObjectContainer, "OK");
                }
                if (btn)
                {
                    btn.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true, false, 0, 0, null, false, false, false, false, 1));
                    return true;
                }
                // 没按钮就直接关
                p["windowClose"]();
                return true;
            }
            catch (err:Error)
            {
            }
            return false;
        }

        private function tmCloseSoulPopups():Boolean
        {
            var closed:Boolean = false;
            try
            {
                // GradualOpenPanel（系统开放提示，武魂50-60级时弹出，有遮罩+禁键）
                var t0:* = def("func.gradualOpen.GradualOpenPanel");
                if (t0 && stage)
                {
                    var p0:* = zcFindChild(stage, t0);
                    if (p0)
                    {
                        // 点击OK按钮关闭
                        var ok0:* = zcFindChildByName(p0 as DisplayObjectContainer, "fla_btnOK");
                        if (ok0)
                        {
                            ok0.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true, false, 0, 0, null, false, false, false, false, 1));
                        }
                        else
                        {
                            p0["hide"]();
                        }
                        // 解除禁键
                        var cfg:* = def("cfg.staticCFG");
                        if (cfg) cfg["gradualOpenStopKey"] = false;
                        closed = true;
                    }
                }
                // GradualPreOpen（预开放提示小面板）
                var t0b:* = def("func.gradualOpen.GradualPreOpen");
                if (t0b && stage)
                {
                    var p0b:* = zcFindChild(stage, t0b);
                    if (p0b)
                    {
                        p0b["hide"]();
                        closed = true;
                    }
                }
                // TravelerSeletePanel（行者/解放选择）
                var t1:* = def("func.traveler.TravelerSeletePanel");
                if (t1 && stage)
                {
                    var p1:* = zcFindChild(stage, t1);
                    if (p1)
                    {
                        p1["windowClose"]();
                        closed = true;
                    }
                }
                // SoulForceUnleashed（魂力解放，只有确定按钮）
                var t2:* = def("ui.soul.SoulForceUnleashed");
                if (t2 && stage)
                {
                    var p2:* = zcFindChild(stage, t2);
                    if (p2)
                    {
                        var ok:* = zcFindChildByName(p2 as DisplayObjectContainer, "fla_btnOK");
                        if (ok)
                        {
                            ok.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true, false, 0, 0, null, false, false, false, false, 1));
                        }
                        else
                        {
                            p2["hide"]();
                        }
                        closed = true;
                    }
                }
            }
            catch (err:Error)
            {
            }
            return closed;
        }

        // 找备选槽位(2/3/4)中未满级的武魂，返回slotId；没有返回0
        private function tmFindBackupSoulToUpgrade():int
        {
            try
            {
                var sm:* = def("data.soul.SoulModel");
                if (!sm)
                {
                    return 0;
                }
                var inst:* = sm["getInstance"]();
                // 优先 2→3→4（备选栏），跳过槽1（出战=神孙策）
                for (var slot:int = 2; slot <= 4; slot++)
                {
                    var s:* = inst["getSoul"](slot);
                    if (s && s["ball"])
                    {
                        var lv:int = int(s["ball"]["soulBallLv"]);
                        if (lv > 0 && lv < TM_SOUL_MAX)
                        {
                            return slot;
                        }
                    }
                }
            }
            catch (err:Error)
            {
            }
            return 0;
        }

        private function tmSoulLevel(slot:int):int
        {
            try
            {
                var sm:* = def("data.soul.SoulModel");
                var s:* = sm["getInstance"]()["getSoul"](slot);
                if (s && s["ball"])
                {
                    return int(s["ball"]["soulBallLv"]);
                }
            }
            catch (err:Error)
            {
            }
            return 0;
        }

        // 喂养武魂：protocol 5646
        private function tmFeedSoul(slot:int, exp:int):void
        {
            try
            {
                var send:* = def("net.protocol.soul.Send");
                if (send)
                {
                    send["sendFeedSoulId"](slot, exp);
                }
            }
            catch (err:Error)
            {
                logLine("[天命兽] feedSoul 异常：" + err.message);
            }
        }

        // 封印武魂：protocol 5658
        private function tmSealSoul(slot:int):void
        {
            try
            {
                var send:* = def("net.protocol.soul.Send");
                if (send)
                {
                    send["sendSealSoulBall"](slot);
                }
            }
            catch (err:Error)
            {
                logLine("[天命兽] sealSoul 异常：" + err.message);
            }
        }

        // 从背包装备第一个武魂到空槽；返回新slotId，失败0
        private function tmEquipNextSoul():int
        {
            try
            {
                var sm:* = def("data.soul.SoulModel");
                var emptySlot:int = int(sm["getInstance"]()["getEmptySlot"]());
                if (emptySlot <= 0)
                {
                    return 0;
                }
                // 遍历背包武魂道具（ItemKind1=1, ItemKind2=16）
                var gl:* = def("data.propData.GoodsList");
                var souls:* = null;
                if (gl)
                {
                    try
                    {
                        souls = gl["getAllSoulItems"] ? gl["getAllSoulItems"]() : null;
                    }
                    catch (e1:Error)
                    {
                    }
                }
                if (!souls)
                {
                    // 兜底：从 g_goodsList 实例
                    var gdc:* = def("data.GameData");
                    var goods:* = gdc ? gdc["g_goodsList"] : null;
                    if (goods && goods["getAllSoulItems"])
                    {
                        souls = goods["getAllSoulItems"]();
                    }
                }
                if (!souls)
                {
                    return 0;
                }
                var n:int = int(souls["length"]);
                for (var i:int = 0; i < n; i++)
                {
                    var item:* = souls[i];
                    // 跳过已装备的
                    var equipped:Boolean = Boolean(sm["getInstance"]()["soulIsEquiped"](int(item["itemId"])));
                    if (!equipped)
                    {
                        var send:* = def("net.protocol.soul.Send");
                        if (send)
                        {
                            send["sendEquipSoulBall"](emptySlot, int(item["itemId"]), int(item["index"]));
                            return emptySlot;
                        }
                    }
                }
            }
            catch (err:Error)
            {
                logLine("[天命兽] 装备武魂异常：" + err.message);
            }
            return 0;
        }

        private function tmVit():int
        {
            try
            {
                var gdc:* = def("data.GameData");
                return gdc && gdc["me"] ? int(gdc["me"]["nowVit"]) : 0;
            }
            catch (err:Error)
            {
            }
            return 0;
        }

        private function tmMaxVit():int
        {
            try
            {
                var gdc:* = def("data.GameData");
                return gdc && gdc["me"] ? int(gdc["me"]["maxVit"]) : 100;
            }
            catch (err:Error)
            {
            }
            return 100;
        }

        private function tmEnergy():int
        {
            try
            {
                var gdc:* = def("data.GameData");
                return gdc && gdc["me"] ? int(gdc["me"]["nowExp"]) : 0;
            }
            catch (err:Error)
            {
            }
            return 0;
        }

        private function tmMaxEnergy():int
        {
            try
            {
                var gdc:* = def("data.GameData");
                return gdc && gdc["me"] ? int(gdc["me"]["maxExp"]) : 80000;
            }
            catch (err:Error)
            {
            }
            return 80000;
        }

        // 在背包中找名字含"活力"或"果"的道具并使用；成功true
        private function tmUseVitalityFruit():Boolean
        {
            try
            {
                var gdc:* = def("data.GameData");
                var goods:* = gdc ? gdc["g_goodsList"] : null;
                if (!goods)
                {
                    return false;
                }
                // getAllItems 或遍历 dic
                var items:* = null;
                try
                {
                    items = goods["getAllItems"] ? goods["getAllItems"]() : null;
                }
                catch (e1:Error)
                {
                }
                if (!items)
                {
                    try
                    {
                        items = goods["m_list"] ? goods["m_list"] : goods["dic"];
                    }
                    catch (e2:Error)
                    {
                    }
                }
                if (!items)
                {
                    return false;
                }
                var n:int = 0;
                try
                {
                    n = int(items["length"]);
                }
                catch (e3:Error)
                {
                    // Dictionary 用 for each
                    for each (var it:* in items)
                    {
                        if (tmTryUseVitItem(it))
                        {
                            return true;
                        }
                    }
                    return false;
                }
                for (var i:int = 0; i < n; i++)
                {
                    if (tmTryUseVitItem(items[i]))
                    {
                        return true;
                    }
                }
            }
            catch (err:Error)
            {
                logLine("[天命兽] 找活力果异常：" + err.message);
            }
            return false;
        }

        private function tmTryUseVitItem(item:*):Boolean
        {
            if (!item)
            {
                return false;
            }
            try
            {
                var name:String = item["name"] != undefined ? String(item["name"]) : "";
                if (name.indexOf("活力") >= 0 || name.indexOf("活力果") >= 0)
                {
                    if (int(item["curHeapNum"]) <= 0) return false;
                    var index:int = int(item["index"]);
                    var itemId:int = int(item["itemId"]);
                    var send:* = def("net.protocol.goods.Send");
                    var gd:* = def("data.GameData");
                    if (gd && (int(gd["g_propCool"]["getValue"](itemId)) > 0
                        || int(gd["g_propCool"]["getValue"]("type" + item["coolType"])) > 0)) return false;
                    if (send && index > 0)
                    {
                        send["useRenew"](index);
                        logLine("[天命兽] ✓ 使用活力果 name=" + name + " itemId=" + itemId + " index=" + index);
                        return true;
                    }
                }
            }
            catch (err:Error)
            {
            }
            return false;
        }
