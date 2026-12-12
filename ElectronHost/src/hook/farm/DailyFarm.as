        // F3 编排：赠心 → 检查武魂（10501/10217） → 固定本 → 创建队伍"活动"分类动态本。
        // 所有武魂战斗策略统一由 FarmFight / SoulCombatRegistry 选择。
        // 神孙策分支跳过 280032 副本。
        //
        // 2026-10-24 用户要求：F3 只做刷副本。副本全部跑完（含跳过）即结束，不再接
        // 日常活动状态机——原 farm/DailyActivities.as（魂力品质/技能灵炼/烽火拼/研习心法/
        // 躲猫猫/过关斩将/卧龙塔/领取奖励）连同 Hook.as 的 include 一并删除。
        // 2026-11-29 UI 开关：赠心阶段是否执行（默认开）。
        public static var giftEnabled:Boolean = true;

        private var _dailyOn:Boolean = false;
        private var _dailyState:String = "OFF";
        private var _dailyTimer:int = -1;
        private var _dailySince:int = 0;
        private var _dailyAccount:int = 0;
        private var _dailyPassIndex:int = 0;
        private var _dailyPassId:int = 0;
        private var _dailyCompleted:int = 0;
        private var _dailyRuns:Object = {};
        private var _dailyBeforeUsed:int = 0;
        private var _dailyBeforeRemaining:int = 0;
        private var _dailyJobs:Array = [];
        private var _dailyJob:Object;
        private var _dailyBudget:Object = {};
        private var _dailyExhausted:Object = {};         // 已打过的"跳过"日志，D_CHECK 重入时不重复刷
        private var _dailyFails:Object = {};             // 122902 重试计数（必定失败，不跳过）
        private var _dailyStopAfterLastFail:Boolean = false; // 最后刷副本失败后，退出副本即停止F3
        private var _dailyPlanBuilt:Boolean = false;
        private var _dailyOwnDungeon:Boolean = false;
        private var _dailyEnterSent:Boolean = false;
        private var _dailyFailExitSent:Boolean = false;   // 失败副本已请求退出（D_FAIL 防重）
        private var _dailyResult:int = -1;
        private var _dailyPortal:int = -1;
        private var _dailyPortalMap:int = -1;
        private var _dailyHooks:Object = {};
        private var _dailyReplies:Object = {};
        private var _dailyQuotaAt:int = 0;
        private var _dailyLogAt:int = 0;
        private var _dailySoulID:int = 0;                       // 本轮 F3 的出战武魂
        private var _dailyCombat:FarmFight;
        private var _jChainAuto:Boolean = false;                // F3自动开启过J连段（结束时恢复原状态）

        private function toggleDaily():void
        {
            if (_dailyOn) { dailyStop("用户从菜单停止"); return; }
            if (dailyInFight() || zcIsInRoom())
            { logLine("[F3] 请先退出队伍/副本后再启动"); return; }
            var gd:* = def("data.GameData");
            if (!gd || !gd["me"]) return;
            _dailyAccount = int(gd["me"]["id"]);
            _dailyOn = true; _dailyPassIndex = 0; _dailyPassId = 0;
            _dailyCompleted = 0; _dailyRuns = {}; _dailyReplies = {};
            _dailyJobs = []; _dailyJob = null; _dailyBudget = {}; _dailyExhausted = {}; _dailyPlanBuilt = false;
            _dailyFails = {}; _dailyStopAfterLastFail = false;
            _dailyOwnDungeon = false;
            _dailySoulID = int(gd["me"]["soulID"]);
            // F3运行期间自动开启J连段（Ctrl+F1同款能力）：战斗策略在Boss技能CD期
            // 虚拟按住J追打；F3结束时恢复用户原开关状态（我们开的才关）。
            if (_jChain && !_jChain.isEnabled) { _jChain.toggleEnabled(); _jChainAuto = true; }
            logLine("[F3启动] 版本=soul-combat-v6 出战武魂=" + _dailySoulID
                + (giftEnabled ? "；赠心→日常功能→" : "；跳过赠心，日常功能→")
                + "所选固定本+动态活动副本"
                + (_jChainAuto ? "；J连段已随F3自动开启" : ""));
            if (giftEnabled) startGiftHearts();
            else dailyAfterHearts();
        }

        private function dailyStop(reason:String):void
        {
            if (_dtOn) dtStop("F3停止，日常任务中断"); // 2026-11-07: 日常任务模块随F3一并停止
            _dailyOn = false;
            JChainBridge.clear();                     // 兜底释放J补刀虚拟按住
            if (_jChainAuto && _jChain && _jChain.isEnabled) _jChain.toggleEnabled();
            _jChainAuto = false;
            if (_dailyTimer >= 0) clearInterval(_dailyTimer);
            _dailyTimer = -1;
            if (_dailyCombat) _dailyCombat.reset();
            heartCleanup(reason);
            dailyReleaseDungeonHooks();
            if (_dailyOwnDungeon)
            {
                try
                {
                    if (dailyInFight()) tmLeave();
                    if (zcIsInRoom()) dailyInstance("control.room.RoomControl")["requestLeaveRoom"]();
                }
                catch (exitError:Error) { logLine("[F3退出异常] " + exitError.toString()); }
            }
            _dailyOwnDungeon = false;
            _dailyState = "OFF";
            logLine("[F3结束] " + reason + "；成功挂心=" + _heartCompleted
                + "；完成副本=" + _dailyCompleted + "；分项=" + HeartProtocolObserver.format(_dailyRuns));
            hudUpdate();
        }

        private function dailyAfterHearts():void
        {
            if (!_dailyOn) return;
            logLine("[F3流程] 赠心阶段结束，先执行勾选的日常功能");
            dtStart();
        }

        // 日常功能（包含煮酒、躲猫猫）全部结束后，再进入副本队列。
        private function dailyTasksFinished(reason:String):void
        {
            if (!_dailyOn) return;
            var gd:* = def("data.GameData");
            if (!gd || !gd["me"] || int(gd["me"]["id"]) != _dailyAccount)
            { dailyStop("日常功能后账号已变化"); return; }
            logLine("[F3流程] 日常功能结束：" + reason + "；现在开始刷选中的副本");
            dailyStartDungeons();
        }

        private function dailyStartDungeons():void
        {
            if (!_dailyOn) return;
            var gd:* = def("data.GameData");
            if (!gd || !gd["me"] || int(gd["me"]["id"]) != _dailyAccount)
            { dailyStop("日常功能后账号已变化"); return; }
            _dailySoulID = int(gd["me"]["soulID"]);
            try
            {
                logLine("[F3武魂检查] soul=" + _dailySoulID + "；使用统一武魂战斗策略");
                _dailyCombat = farm();
                _dailyCombat.reset();
                for each (var pid:int in [5377,5387,5451,28724,793]) dailyDungeonHook(pid);
                _dailyTimer = setInterval(dailyDungeonTick, 100);
                dailyRefreshQuota("D_CHECK");
            }
            catch (err:Error) { dailyStop("副本初始化失败：" + err.toString()); }
        }

        private function dailySetState(state:String):void
        {
            if (state != "D_FIGHT" && _dailyCombat) _dailyCombat.reset();
            logLine("[F3副本阶段] " + _dailyState + " → " + state + " 副本=" + _dailyPassId);
            _dailyState = state; _dailySince = getTimer(); _dailyLogAt = _dailySince;
            hudUpdate();
        }

        private function dailyRefreshQuota(state:String):void
        {
            delete _dailyReplies[5377];
            dailySetState(state);
            dailyRequestQuota();
        }

        private function dailyRequestQuota():void
        {
            _dailyQuotaAt = getTimer();
            def("net.protocol.pass.Send")["getPassList"]();
            logLine("[F3次数请求] getPassList，等待5377刷新服务器累计次数");
        }

        private function dailyBuildPlan():void
        {
            var model:* = dailyInstance("data.Adventure.AdventureModel");
            var activities:Array = DungeonScan.activityJobs(model, dailyInstance("ui.adventure.AdventureMapContorl"),
                dailyInstance("func.sportGameThird.data.SportGameActivityConfigData")["m_notAdventureIdMap"], logLine);
            _dailyJobs = DailyDungeonPlan.jobs(model, activities);
            _dailyPlanBuilt = true;
            var names:Array = [];
            for each (var job:Object in _dailyJobs)
                names.push(job.id + "/" + job.passId + ":" + job.name + "(" + (job.source ? job.source : "?") + ")");
            logLine("[F3副本计划] 固定本+最后刷+当前活动，共=" + _dailyJobs.length + "；" + names.join(" | "));
        }

        private function dailyQuota(job:Object):Object
        {
            return DailyDungeonPlan.quota(def("data.GameData"), dailyInstance("data.Adventure.AdventureModel"),
                dailyInstance("control.room.RoomControl"), job, int(_dailyRuns[job.id]));
        }

        // 每天一次副本的落地标记（2026-10-24 用户实测 700003 被打完次数）。
        // 记在"进入战斗"这一刻：服务器是在进本时扣次数的、失败不返还，所以卡死/失败
        // 那一轮同样要标记，否则下一次 F3 会再进一次再烧一次。
        private function markDailyOnce():void
        {
            if (!DailyDungeonPlan.isPerDayOnce(_dailyPassId)) return;
            if (DailyDungeonPlan.doneToday(_dailyPassId)) return;
            DailyDungeonPlan.markDoneToday(_dailyPassId);
            logLine("[F3今日标记] " + _dailyPassId + " 每天一次：今日已消耗该本次数，完成后不再重试");
        }

        // 进了本但从未进入战斗（进本流程本身失败，次数可能还没扣）→ 放行今天的额度。
        private function releaseDailyOnce():void
        {
            if (!DailyDungeonPlan.isPerDayOnce(_dailyPassId)) return;
            if (!DailyDungeonPlan.doneToday(_dailyPassId)) return;
            DailyDungeonPlan.releaseToday(_dailyPassId);
            logLine("[F3今日标记] " + _dailyPassId + " 进本失败且未进入战斗，今日额度已放行");
        }

        // 顺序选本：同一本刷到本流程预算用尽才前进游标。
        //
        // 2026-10-24 曾改成"绕圈轮转"（每本各刷一次再回起点），理由是共享限制组(limitGroup)
        // 下同组动态副本共用一个剩余次数池，贪心重复会把整池打空、兄弟本全部被跳过。
        // 但实测日志（hook-log-50469）本队列 10 个副本各占独立共享组
        // （31/32/33/165/133/51/52/53/294/295），根本不存在同组兄弟本——轮转只带来代价：
        // 290042 从序列第 13 个本提前到第 6 个本，角色累计消耗更大、更容易死在那一本，
        // 表面症状就是"每个本只打一次就停"（分项恒为前 5 本各 1 次）。故恢复原顺序行为。
        // 游标只前进不绕回，整队列走完即结束；进不了本的副本仍逐个跳过、不终止整轮。
        private function dailyChooseDungeon():void
        {
            if (_dailyJobs.length == 0) { dailyStop("无副本计划"); return; }
            while (_dailyPassIndex < _dailyJobs.length)
            {
                _dailyJob = _dailyJobs[_dailyPassIndex];
                _dailyPassId = int(_dailyJob.id);
                // 黑名单副本（2026-10-24 已清空，见 BLOCKED_PASSES 注释）。
                if (DailyDungeonPlan.isBlocked(_dailyPassId))
                { logLine("[F3副本跳过] " + _dailyPassId + " 黑名单副本（F3永久排除）"); _dailyPassIndex++; continue; }
                // 每天一次的副本（700003）：今日已进过就直接跳过，不读服务器次数——
                // 服务器把组 31 的次数记在 700002 头上，700003 自己的计数恒为 0。
                if (DailyDungeonPlan.isPerDayOnce(_dailyPassId) && DailyDungeonPlan.doneToday(_dailyPassId))
                {
                    if (!_dailyExhausted[_dailyPassId])
                    {
                        _dailyExhausted[_dailyPassId] = true;
                        logLine("[F3副本跳过] " + _dailyPassId + " 今日已进过一次（每天一次，组内次数已扣且失败不返还，不再重试）");
                    }
                    _dailyPassIndex++; continue;
                }
                var quota:Object = dailyQuota(_dailyJob);
                if (!quota)
                { logLine("[F3副本跳过] " + _dailyPassId + " 当前版本/账号缺少副本配置"); _dailyPassIndex++; continue; }
                _dailyJob.passId = int(quota.passId);
                logLine("[F3副本次数] entry=" + _dailyPassId + " pass=" + quota.passId + " 来源=" + _dailyJob.source
                    + " 共享组=" + quota.group + " 限次=" + quota.limited
                    + " 组已用合计=" + quota.used + " 本本计数=" + quota.usedSelf
                    + " 游戏上限=" + quota.total
                    + " 游戏剩余=" + quota.serverRemaining + " 本流程剩余=" + quota.remaining
                    + (DailyDungeonPlan.isPerDayOnce(_dailyPassId)
                        ? " 每天一次" + (DailyDungeonPlan.doneToday(_dailyPassId) ? "(今日已进)" : "(今日未进)") : ""));
                if (int(quota.remaining) <= 0)
                {
                    if (!_dailyExhausted[_dailyPassId])
                    {
                        _dailyExhausted[_dailyPassId] = true;
                        logLine("[F3副本跳过] " + _dailyPassId + (DailyDungeonPlan.isPerDayOnce(_dailyPassId)
                            ? " 每天一次且今日已进过，不再重复" : " 剩余次数为0"));
                        // 共享限制组诊断：动态活动副本常与别的活动本同组，剩余 0 时打出组内
                        // 构成，可核对组上限与组内每个副本各已用多少次。
                        if (int(quota.group) > 0)
                            logLine("[F3共享组诊断] " + _dailyPassId + " " + quota.detail);
                    }
                    _dailyPassIndex++; continue;
                }
                if (_dailyBudget[_dailyPassId] == null) _dailyBudget[_dailyPassId] = int(quota.remaining);
                if (int(_dailyRuns[_dailyPassId]) >= int(_dailyBudget[_dailyPassId]))
                {
                    // 已达本流程预算（次数未同步/已跨日）：跳过该副本继续下一本，不终止整轮。
                    if (!_dailyExhausted[_dailyPassId])
                    {
                        _dailyExhausted[_dailyPassId] = true;
                        logLine("[F3副本跳过] " + _dailyPassId + " 已达本流程预算=" + _dailyBudget[_dailyPassId]
                            + "（次数未同步或已跨日）");
                    }
                    _dailyPassIndex++; continue;
                }
                if (enterDailyDungeon(_dailyPassId, quota)) return;
                _dailyPassIndex++;
            }
            // 所选副本全部跑完（日常功能已在副本队列前执行），结束本轮。
            dailyStop("选中的副本队列处理完成");
        }

        // 2026-10-28 用户要求：单个副本无法通关不再终止整个F3——
        // 本流程剩余次数作废、游标前移，退出后继续下一副本。
        // 服务器在进本时就扣次数、失败不返还，所以失败那一轮不用回滚次数，
        // 只需让 dailyChooseDungeon 下次从游标后的下一本开始。
        //
        // 2026-11-07 用户要求两条新规则：
        //   1. 122902 必定失败：失败后重新进入继续刷（不跳过），直到服务器剩余次数为0；
        //   2. 290042/290094/290142 排在副本池最后刷：其中一个无法通关则停止整个F3。
        private function dailyFailCurrent(reason:String):void
        {
            // 122902 必定失败（2026-11-07）：不跳过，重新进入继续尝试。
            // 服务器在进本时就扣次数、失败不返还，所以每次失败消耗一次服务器次数；
            // 剩余次数为0时 dailyChooseDungeon 自然跳过，不会无限循环。
            // 另加 _dailyFails 预算兜底：即使服务器未扣次数也最多重试 _dailyBudget 次。
            if (_dailyPassId == 122902)
            {
                _dailyFails[_dailyPassId] = int(_dailyFails[_dailyPassId]) + 1;
                if (int(_dailyFails[_dailyPassId]) >= int(_dailyBudget[_dailyPassId]))
                {
                    logLine("[F3副本失败] " + _dailyPassId + "：" + reason
                        + "；已达重试预算=" + _dailyBudget[_dailyPassId]
                        + "，跳过剩余次数，继续下一副本");
                    _dailyBudget[_dailyPassId] = int(_dailyRuns[_dailyPassId]);
                    _dailyExhausted[_dailyPassId] = true;
                    _dailyPassIndex++;
                    _dailyFailExitSent = false;
                    dailySetState("D_FAIL");
                    return;
                }
                logLine("[F3副本失败] " + _dailyPassId + "：" + reason
                    + "；122902必定失败，重新进入继续尝试（不跳过，第"
                    + _dailyFails[_dailyPassId] + "次失败/预算" + _dailyBudget[_dailyPassId]
                    + "，直到剩余次数为0）");
                _dailyFailExitSent = false;
                dailySetState("D_FAIL");
                return;
            }
            // 最后刷副本无法通关（2026-11-07）：退出后停止整个 F3，不再刷其他副本。
            if (DailyDungeonPlan.isLastPass(_dailyPassId))
            {
                logLine("[F3副本失败] " + _dailyPassId + "：" + reason
                    + "；该副本位于最后刷序列且无法通关，停止F3（其他副本不再继续刷）");
                _dailyStopAfterLastFail = true;
                _dailyFailExitSent = false;
                dailySetState("D_FAIL");
                return;
            }
            logLine("[F3副本失败] " + _dailyPassId + "：" + reason
                + "；跳过剩余次数，继续下一副本");
            _dailyBudget[_dailyPassId] = int(_dailyRuns[_dailyPassId]); // 剩余次数视为耗尽
            _dailyExhausted[_dailyPassId] = true;
            _dailyPassIndex++;
            _dailyFailExitSent = false;
            dailySetState("D_FAIL");
        }

        // 统一进本入口：校验原生资格 → 建房 → 等待原生进本，必要时从自己的房间发开始。
        private function enterDailyDungeon(passId:int, quota:Object):Boolean
        {
            var rc:* = dailyInstance("control.room.RoomControl");
            if (dailyInFight() || zcIsInRoom()) throw new Error("进入副本前仍在其他房间/副本");
            var ad:* = dailyInstance("data.Adventure.AdventureModel")["getDataById"](passId);
            if (!DungeonScan.visibleActivity(ad, dailyInstance("ui.adventure.AdventureMapContorl"),
                dailyInstance("func.sportGameThird.data.SportGameActivityConfigData")["m_notAdventureIdMap"]))
            { logLine("[F3副本跳过] " + passId + " 日期未开放或原生列表隐藏"); return false; }
            // 魂力解放可能把 SoulModel.curShowSoul 指向备选武魂（没带天命兽），
            // checkCanEnter 用 getCurSoulId() 判断 → 先还原为出战槽再校验，避免误跳过
            SoulSelectionFix.restore(def, logLine);
            if (!rc["checkTime"](passId) || !rc["checkLevelEnough"](passId, true)
                || !rc["checkGPEnough"](passId) || !rc["checkCanEnter"](passId))
            { logLine("[F3副本跳过] " + passId + " 原生等级/时间/GP/武魂资格不满足"); return false; }
            var me:* = def("data.GameData")["me"];
            if (ad && int(ad["vit"]) > int(me["nowVit"]))
            { logLine("[F3副本跳过] " + passId + " 活力不足"); return false; }
            _dailyBeforeUsed = int(quota.used);
            _dailyBeforeRemaining = int(quota.serverRemaining);
            _dailyEnterSent = false; _dailyResult = -1;
            _dailyFailExitSent = false;
            _dailyPortal = -1; _dailyPortalMap = -1;
            _dailySawReward = false; _dailyCardAt = 0; _dailyEvalTried = false; _dailyQuietAt = 0;
            delete _dailyReplies[5387]; delete _dailyReplies[5451];
            _dailyOwnDungeon = true;
            tmUncheckStory();
            dailySetState("D_ENTER");
            logLine("[F3进入副本] id=" + passId + " 已用=" + quota.used + " 剩余=" + quota.remaining);
            rc["requestAccessToOnePass"](passId);
            return true;
        }

        private function dailyDungeonTick():void
        {
            if (!_dailyOn) return;
            try
            {
                var now:int = getTimer();
                var gd:* = def("data.GameData");
                var me:* = gd ? gd["me"] : null;
                if (!me || int(me["id"]) != _dailyAccount) { dailyStop("账号已切换或离线"); return; }
                if (now - _dailyLogAt > 5000)
                {
                    _dailyLogAt = now;
                    logLine("[F3副本心跳] state=" + _dailyState + " id=" + _dailyPassId + " map=" + me["mapID"]
                        + " HP=" + me["HP"] + " 位置=(" + me["x"] + "," + me["y"] + ") room=" + zcIsInRoom() + " fight=" + dailyInFight()
                        + " result=" + _dailyResult + " 战斗=" + (_dailyCombat ? _dailyCombat.status : "-"));
                }
                switch (_dailyState)
                {
                    case "D_CHECK":
                        if (!_dailyReplies[5377])
                        { if (now - _dailySince > 20000) dailyStop("刷新副本次数超时"); return; }
                        if (!_dailyPlanBuilt) dailyBuildPlan();
                        dailyChooseDungeon(); break;
                    case "D_ENTER":
                        if (dailyInFight())
                        {
                            markDailyOnce();
                            dailySetState("D_FIGHT"); return;
                        }
                        if (!_dailyEnterSent && zcIsInRoom() && now - _dailySince > 2500)
                        {
                            var room:* = dailyInstance("control.room.RoomControl");
                            if (int(room["stateData"]["roomType"]) != _dailyPassId
                                && int(room["stateData"]["roomType"]) != int(_dailyJob.passId))
                                throw new Error("已进入非目标副本的房间");
                            _dailyEnterSent = true;
                            room["requestEnterPass"](_dailyPassId);
                            logLine("[F3房间开始] requestEnterPass=" + _dailyPassId);
                        }
                        if (now - _dailySince > 30000)
                        { releaseDailyOnce(); dailyFailCurrent("进入副本超时"); return; }
                        break;
                    case "D_FIGHT":
                        if (_dailyResult == 0)
                        { dailyFailCurrent("服务器判定副本失败"); return; }
                        if (_dailyResult == 1 || dailyHandleSettlement(now))
                        { dailySetState("D_SETTLE"); return; }
                        if (now - _dailySince > 600000) { dailyFailCurrent("副本战斗超过10分钟"); return; }
                        // 加载由共用核心每 50ms 检查，不重复 reset 武魂计数，也不等目标刷新。
                        if (Boolean(me["isDead"]) || Number(me["HP"]) <= 0)
                        { dailyFailCurrent("角色死亡"); return; }
                        if (!dailyInFight()) { dailyFailCurrent("未收到通关结果就离开副本"); return; }
                        attackDailyMonstersAndAdvance(now);
                        break;
                    case "D_FAIL":
                        // 2026-10-28：失败副本先退出房间/副本，再回 D_CHECK 选下一本。
                        // 不统计完成、不结算、次数不回滚（服务器进本已扣且失败不返还）。
                        // 2026-11-07：最后刷副本失败时，退出后直接停止整个 F3。
                        if (dailyInFight() || zcIsInRoom())
                        {
                            if (now - _dailySince > 20000)
                            { dailyStop("副本失败退出超时：" + _dailyPassId); return; }
                            if (!_dailyFailExitSent)
                            {
                                _dailyFailExitSent = true;
                                if (dailyInFight()) tmLeave();
                                if (zcIsInRoom()) dailyInstance("control.room.RoomControl")["requestLeaveRoom"]();
                                logLine("[F3副本失败退出] " + _dailyPassId + " 已请求离开房间/副本");
                            }
                            return;
                        }
                        if (now - _dailySince < 1000) return;
                        _dailyOwnDungeon = false;
                        if (_dailyStopAfterLastFail)
                        {
                            _dailyStopAfterLastFail = false;
                            dailyStop("最后刷副本无法通关：" + _dailyPassId);
                            return;
                        }
                        dailyRefreshQuota("D_CHECK");
                        break;
                    case "D_SETTLE":
                        if (now - _dailySince > 90000) { dailyFailCurrent("副本结算超时"); return; }
                        if (dailyHandleSettlement(now)) { _dailyQuietAt = 0; return; }
                        if (!_dailySawReward && dailyInFight()) return;
                        if (_dailyQuietAt == 0) _dailyQuietAt = now;
                        if (now - _dailyQuietAt < 8000) return;
                        dailySetState("D_EXIT");
                        if (dailyInFight()) tmLeave();
                        if (zcIsInRoom()) dailyInstance("control.room.RoomControl")["requestLeaveRoom"]();
                        break;
                    case "D_EXIT":
                        if (dailyInFight() || zcIsInRoom())
                        { if (now - _dailySince > 20000) { dailyFailCurrent("副本退出超时"); return; } return; }
                        if (now - _dailySince < 1000) return;
                        _dailyOwnDungeon = false;
                        dailyRefreshQuota("D_VERIFY");
                        break;
                    case "D_VERIFY":
                        if (!_dailyReplies[5377])
                        { if (now - _dailySince > 20000) dailyStop("结算后刷新次数超时"); return; }
                        var quota:Object = dailyQuota(_dailyJob);
                        if (!quota) { dailyStop("结算后副本配置消失"); return; }
                        if (quota.limited && int(quota.used) <= _dailyBeforeUsed
                            && int(quota.serverRemaining) >= _dailyBeforeRemaining)
                        {
                            // 服务器次数未同步（2026-10-24）：单个副本异常不再终止整轮 F3——
                            // 标记该副本本流程预算已耗尽并跳到下一本。否则一个副本遇到一次
                            // 次数异常，整个 F3 就会"打一个就停"。
                            if (now - _dailySince > 20000)
                            {
                                logLine("[F3副本跳过] " + _dailyPassId + " 结算后服务器次数未减少，本流程不再重复该副本");
                                _dailyBudget[_dailyPassId] = int(_dailyRuns[_dailyPassId]);
                                _dailyPassIndex++;
                                dailySetState("D_CHECK");
                                return;
                            }
                            if (now - _dailyQuotaAt >= 2000)
                            { delete _dailyReplies[5377]; dailyRequestQuota(); }
                            return;
                        }
                        _dailyCompleted++;
                        _dailyRuns[_dailyPassId] = int(_dailyRuns[_dailyPassId]) + 1;
                        // 无限次副本（limited=false）打一次即换下一本；限次本刷到本流程预算用尽。
                        if (!quota.limited) quota.remaining = 0;
                        logLine("[F3副本完成] id=" + _dailyPassId + " 已用=" + quota.used
                            + " 剩余=" + quota.remaining + " 游戏剩余=" + quota.serverRemaining);
                        // 顺序刷本（2026-10-24 恢复原行为，见 dailyChooseDungeon 注释）：
                        // 700003 每日只需 1 次；无限次本刷 1 次；其余刷到剩余额度为 0。
                        if (!quota.limited || _dailyPassId == 700003 || int(quota.remaining) == 0) _dailyPassIndex++;
                        dailySetState("D_CHECK"); // 本次5377已完成，下一拍按真实剩余额度选本。
                        break;
                }
            }
            catch (err:Error) { dailyStop("副本异常：" + err.toString() + " stack=" + err.getStackTrace()); }
        }

        // 攻击与自动下一关的统一调用点；战斗控制器只使用游戏原生按键。
        private function attackDailyMonstersAndAdvance(now:int):void
        {
            var me:* = def("data.GameData")["me"];
            _dailyCombat.attackAndAdvance(now, int(_dailyJob.passId),
                _dailyPortalMap == int(me["mapID"]) ? _dailyPortal : -1);
        }

        private function dailyDungeonHook(pid:int):void
        {
            var dictionary:* = def("signal.NetData")["g_msgDic"];
            var original:* = dictionary[pid];
            if (!(original is Function)) throw new Error("缺少副本回调：" + pid);
            var wrapper:Function = HeartProtocolObserver.wrap(original,
                function(packet:ByteArray):Object
                {
                    var info:Object = {at:getTimer()};
                    if (pid == 5387) info.result = packet.readByte();
                    else if (pid == 28724 || pid == 793) info.id = packet.readInt();
                    return info;
                },
                function(info:Object):void
                {
                    if (!_dailyOn || !info) return;
                    _dailyReplies[pid] = info;
                    if (pid == 5387) _dailyResult = int(info.result) == 0 ? 0 : 1;
                    if (pid == 5451) _dailyResult = 1;
                    if (pid == 28724)
                    { _dailyPortal = int(info.id); _dailyPortalMap = int(def("data.GameData")["me"]["mapID"]); }
                    if (pid == 793) { _dailyPortal = -1; _dailyPortalMap = -1; if (_dailyCombat) _dailyCombat.roomChanged(); }
                    logLine("[F3副本回包] pid=" + pid + " " + HeartProtocolObserver.format(info) + " state=" + _dailyState);
                },
                function(err:Error, phase:String):void { heartSafeLog("[F3协议观察异常] pid=" + pid + " " + phase + " " + err.toString()); });
            _dailyHooks[pid] = {original:original, wrapper:wrapper}; dictionary[pid] = wrapper;
        }

        private function dailyReleaseDungeonHooks():void
        {
            var nd:* = def("signal.NetData");
            var dictionary:* = nd ? nd["g_msgDic"] : null;
            for (var key:String in _dailyHooks)
            {
                var hook:Object = _dailyHooks[key];
                if (dictionary && dictionary[int(key)] === hook.wrapper) dictionary[int(key)] = hook.original;
            }
            _dailyHooks = {};
        }
