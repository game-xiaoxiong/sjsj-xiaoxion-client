        // ================================================================
        // F1 城池征战（F1）—— Hook.as 的片段文件。
        // 由 Hook.as 中的  include "farm/CampaignFarm.as";
        // 在编译期内联进 Hook 类，字段/方法仍属于同一个类，
        // 改这里等于改 Hook.as（成员互不重名即可互相调用）。
        // ================================================================

        // ===== F1 城池征战 常量 =====
        private static const ZC_PASS_ID:int = 117501;
        private static const ZC_TICK_MS:int = 500;
        private static const ZC_PREP_WAIT:int = 2500;
        private static const ZC_SEARCH_TIMEOUT:int = 120000;
        private static const ZC_CHALLENGE_TIMEOUT:int = 25000;
        private static const ZC_FIGHT_TIMEOUT:int = 420000;
        private static const ZC_REPAIR_WAIT:int = 8000;
        private static const ZC_RETRY_WAIT:int = 5000;
        private static const ZC_COOLDOWN_WAIT:int = 6000;      // 战斗结束后多等一会（加载动画）
        private static const ZC_WALL_FIX_AT:int = 100;
        private static const ZC_DONATE_FAIL_MAX:int = 3;
        private static const ZC_MAINTAIN_UPGRADE_WAIT:int = 3500;
        private static const ZC_MAINTAIN_DONATE_WAIT:int = 4000;
        private static const ZC_SEARCH_ENSURE_CLICK:int = 5000; // 匹配5秒无果则点一次「继续寻找」
        private static const ZC_HEARTBEAT_MS:int = 15000;
        private static const ZC_SKILL_INTERVAL_MS:int = 300;    // 放技能间隔
        private static const ZC_BUILDING_MAX:int = 25;
        private static const ZC_EGG_CHECK_INTERVAL:int = 200;  // 每200轮检查一次异兽营孵蛋
        private static const ZC_GODCAMP_DAILY:int = 5000;
        private static const ZC_DONATE_KEEP_FOOD:int = 200;     // 捐献后至少保留的肉块

        // 征战状态机
        private static const ZC_OFF:int = 0;
        private static const ZC_PREP:int = 1;
        private static const ZC_REPAIR:int = 2;
        private static const ZC_SEARCH:int = 3;
        private static const ZC_CHALLENGE:int = 4;
        private static const ZC_FIGHT:int = 5;
        private static const ZC_COOLDOWN:int = 6;
        private static const ZC_RETRY:int = 7;
        private static const ZC_MAINTAIN:int = 8;

        // MAINTAIN 子步骤
        private static const MT_UPGRADE:int = 0;
        private static const MT_WAIT_UPGRADE:int = 1;
        private static const MT_DONATE:int = 2;
        private static const MT_WAIT_DONATE:int = 3;
        private static const MT_FINAL:int = 4;

        // ===== F1 城池征战 状态 =====
        private var _zcOn:Boolean = false;
        private var _zcState:int = ZC_OFF;
        private var _zcSince:int = 0;
        private var _zcTickId:int = -1;
        private var _zcMsg:String = "未运行（F1 开启）";
        private var _zcRounds:int = 0;
        private var _zcHooked:Boolean = false;
        private var _zcMatchPid:int = 0;
        private var _zcGotMatch:Boolean = false;
        private var _zcDonateRet:int = -9999;
        private var _zcDonateFails:int = 0;
        private var _zcEnteredRoom:Boolean = false;
        private var _zcMaintainStep:int = MT_UPGRADE;
        private var _zcUpgradeRet:int = -9999;
        private var _zcGodCampRet:int = -9999;
        private var _zcLastHeartbeat:int = 0;
        private var _zcSkillLast:int = 0;
        private var _zcSearchEnsureDone:Boolean = false;
        private var _zcChallengeRetried:Boolean = false;
        private var _zcLastInRoom:Boolean = false;
        private var _zcRoomEnterAt:int = 0;
        private var _zcRoomExitAt:int = 0;
        private var _zcEvaluateAuto:Boolean = false;
        private var _zcJChainAuto:Boolean = false;      // F1自动开启过J连段（结束时恢复原状态）
        private var _zcEggInitDone:Boolean = false;          // 异兽营孵蛋初始检查是否完成

        // ===== F1 城池征战 =====
        private function toggleCampaign():void
        {
            if (_zcOn)
            {
                _zcOn = false;
                if (_zcTickId >= 0)
                {
                    clearInterval(_zcTickId);
                    _zcTickId = -1;
                }
                zcCloseAttackPanel();
                zcSetState(ZC_OFF);
                if (_farm) _farm.reset();
                JChainBridge.clear();
                if (_zcJChainAuto && _jChain && _jChain.isEnabled) _jChain.toggleEnabled();
                _zcJChainAuto = false;
                _zcMsg = "已停止（可随时 F1 再开）";
                logLine("[F1城池] 城池征战已停止（完成 " + _zcRounds + " 轮）");
                hudUpdate();
                return;
            }
            // F1运行期间自动开启J连段（2026-10-23 统一攻击）：战斗策略在技能空档期
            // 虚拟按住J追打；F1结束时恢复用户原开关状态（我们开的才关）。
            if (_jChain && !_jChain.isEnabled) { _jChain.toggleEnabled(); _zcJChainAuto = true; }
            zcInstallHooks();
            if (_dailyOn) dailyStop("切换到城池征战");
            _zcOn = true;
            _tmPortalId = -1;
            _tmPortalFrom28724 = false;
            _zcRounds = 0;
            _zcDonateFails = 0;
            _zcGotMatch = false;
            _zcEnteredRoom = false;
            _zcSearchEnsureDone = false;
            _zcChallengeRetried = false;
            _zcEvaluateAuto = false;
            _zcLastHeartbeat = getTimer();
            aiNewSession("启动 F1 城池征战");
            logLine("[F1城池] 城池征战启动：先刷新城池数据…");
            logLine("[城池战斗] 托管=" + aiModeName() + "（可从底部菜单切换AI）");
            zcRequestData();
            zcSetState(ZC_PREP);
            if (_zcTickId < 0)
            {
                _zcTickId = setInterval(zcTick, ZC_TICK_MS);
            }
            hudUpdate();
        }

        private function zcSetState(s:int):void
        {
            if (_zcState == ZC_FIGHT && s != ZC_FIGHT && _farm) _farm.reset();
            if (_zcState != s)
            {
                logLine("[F1城池] 【状态】" + zcStateNameByInt(_zcState) + " → " + zcStateNameByInt(s));
            }
            _zcState = s;
            _zcSince = getTimer();
            _zcGotMatch = false;
            _zcEnteredRoom = false;
            _zcSearchEnsureDone = false;
            _zcChallengeRetried = false;
            if (s == ZC_MAINTAIN)
            {
                _zcMaintainStep = MT_UPGRADE;
            }
            if (s == ZC_OFF)
            {
                _zcMsg = "未运行（F1 开启）";
            }
        }

        private function zcStateNameByInt(s:int):String
        {
            switch (s)
            {
                case ZC_PREP: return "刷新数据";
                case ZC_REPAIR: return "修墙";
                case ZC_SEARCH: return "匹配";
                case ZC_CHALLENGE: return "进本";
                case ZC_FIGHT: return "战斗";
                case ZC_COOLDOWN: return "冷却";
                case ZC_RETRY: return "重试等待";
                case ZC_MAINTAIN: return "仓库维护";
            }
            return "未运行";
        }

        private function zcStateName():String
        {
            return zcStateNameByInt(_zcState);
        }

        private function zcTick():void
        {
            if (!_zcOn)
            {
                return;
            }
            var now:int = getTimer();
            var inRoom:Boolean = zcIsInRoom();

            // 房间进出沿检测（详细日志）
            if (inRoom != _zcLastInRoom)
            {
                if (inRoom)
                {
                    _zcRoomEnterAt = now;
                    logLine("[F1城池] ◈ 检测到进入房间 isInRoom=true（" + (now - _t0) / 1000 + "s）");
                }
                else
                {
                    _zcRoomExitAt = now;
                    logLine("[F1城池] ◈ 检测到离开房间 isInRoom=false（距进房 "
                        + (_zcRoomEnterAt > 0 ? (now - _zcRoomEnterAt) / 1000 : -1) + "s）");
                }
                _zcLastInRoom = inRoom;
            }

            // 手动/意外进了别的战斗：等打完
            if ((_zcState == ZC_PREP || _zcState == ZC_COOLDOWN || _zcState == ZC_RETRY
                || _zcState == ZC_MAINTAIN) && inRoom)
            {
                _zcMsg = "等待当前战斗结束…";
                zcAutoConfirmEvaluate();
                return;
            }

            // 心跳日志（SEARCH/CHALLENGE/FIGHT 每15秒）
            if (now - _zcLastHeartbeat > ZC_HEARTBEAT_MS)
            {
                _zcLastHeartbeat = now;
                var wareHb:Object = zcWare();
                logLine("[F1城池] ♥ 心跳[" + zcStateName() + "] inRoom=" + inRoom
                    + " 仓库=" + wareHb.used + "/" + wareHb.cap
                    + " 耐久=" + zcWallDuration() + "% 轮数=" + _zcRounds);
            }

            switch (_zcState)
            {
                case ZC_PREP:
                    if (now - _zcSince < ZC_PREP_WAIT)
                    {
                        _zcMsg = "刷新城池数据…";
                        return;
                    }
                    var stopp:String = zcCheckStop();
                    if (stopp)
                    {
                        zcStop(stopp);
                        return;
                    }
                    // 2026-10-25 用户要求：主城25级时启动孵蛋管理（初始检查）
                    if (!_zcEggInitDone && zcIsHomeMaxLevel())
                    {
                        zcEggManage("初始检查");
                        _zcEggInitDone = true;
                    }
                    // 仓库满 → 优先升级/捐献腾地方，而不是直接停
                    var ware:Object = zcWare();
                    if (ware.full)
                    {
                        logLine("[F1城池] 仓库已满（" + ware.used + "/" + ware.cap + "）→ 进入维护（升级/捐献）");
                        zcSetState(ZC_MAINTAIN);
                        return;
                    }
                    if (zcWallDuration() < ZC_WALL_FIX_AT && _zcDonateFails < ZC_DONATE_FAIL_MAX)
                    {
                        if (zcStartRepair())
                        {
                            zcSetState(ZC_REPAIR);
                            return;
                        }
                    }
                    if (zcStartSearch())
                    {
                        zcSetState(ZC_SEARCH);
                        logLine("[F1城池] 已打开征战界面（耐久 " + zcWallDuration()
                            + "%，肉块 " + zcAttackFood() + "，仓库 " + ware.used + "/" + ware.cap + "）");
                    }
                    else
                    {
                        zcStop("打开征战界面失败（openMainPanel 未弹出面板）");
                    }
                    break;

                case ZC_MAINTAIN:
                    zcMaintainTick(now);
                    break;

                case ZC_REPAIR:
                    if (_zcDonateRet != -9999)
                    {
                        var ret:int = _zcDonateRet;
                        _zcDonateRet = -9999;
                        if (ret == 1)
                        {
                            _zcDonateFails = 0;
                            logLine("[F1城池] ✓ 城墙维修成功（回包=1），复查耐久…");
                        }
                        else
                        {
                            _zcDonateFails++;
                            logLine("[F1城池] ✗ 城墙维修失败，回包=" + ret
                                + (_zcDonateFails >= ZC_DONATE_FAIL_MAX ? "（已达上限，不再自动维修）" : ""));
                        }
                        zcSetState(ZC_PREP);
                        return;
                    }
                    if (now - _zcSince > ZC_REPAIR_WAIT)
                    {
                        _zcDonateFails++;
                        logLine("[F1城池] ✗ 维修城墙无回包（等待超时），失败 " + _zcDonateFails + " 次");
                        zcSetState(ZC_PREP);
                    }
                    break;

                case ZC_SEARCH:
                    // 自动确认结算面板（防止残留）
                    zcAutoConfirmEvaluate();
                    // 进本按钮兜底：匹配5秒无果且面板在，点一次「继续寻找」
                    if (!_zcSearchEnsureDone && !_zcGotMatch
                        && now - _zcSince > ZC_SEARCH_ENSURE_CLICK)
                    {
                        _zcSearchEnsureDone = true;
                        if (zcClickAttackBtn("fla_btnContinue"))
                        {
                            logLine("[F1城池] 匹配5秒无30509回包 → 已兜底点击「继续寻找」");
                        }
                        else
                        {
                            var pChk:* = zcFindAttackPanel();
                            logLine("[F1城池] 匹配5秒无回包且找不到继续寻找按钮（面板" +
                                (pChk ? "在但按钮不可点" : "不在）") + "）");
                        }
                    }
                    if (_zcGotMatch)
                    {
                        var myId:int = zcMyId();
                        if (_zcMatchPid != myId)
                        {
                            zcDoChallenge();
                            logLine("[F1城池] ✓ 匹配成功（城主id=" + _zcMatchPid + "，我的id=" + myId + "）→ 自动挑战");
                        }
                        else
                        {
                            logLine("[F1城池] ✓ 匹配到自己的城池（id=" + _zcMatchPid + "），游戏自动进本");
                        }
                        zcSetState(ZC_CHALLENGE);
                        return;
                    }
                    if (now - _zcSince > ZC_SEARCH_TIMEOUT)
                    {
                        logLine("[F1城池] ✗ 匹配超时（" + (ZC_SEARCH_TIMEOUT / 1000) + "秒）→ 关面板重试");
                        zcCloseAttackPanel();
                        zcSetState(ZC_RETRY);
                    }
                    break;

                case ZC_CHALLENGE:
                    zcAutoConfirmEvaluate();
                    if (inRoom)
                    {
                        zcSetState(ZC_FIGHT);
                        _zcEnteredRoom = true;
                        _zcSince = now;
                        logLine("[F1城池] ✓ 已进入征战副本 " + ZC_PASS_ID + "，开始自动战斗（自动放技能）");
                        return;
                    }
                    if (now - _zcSince > ZC_CHALLENGE_TIMEOUT)
                    {
                        if (!_zcChallengeRetried)
                        {
                            _zcChallengeRetried = true;
                            logLine("[F1城池] ✗ 进本超时（" + (ZC_CHALLENGE_TIMEOUT / 1000)
                                + "秒）→ 再发一次挑战请求");
                            zcDoChallenge();
                            _zcSince = now;
                        }
                        else
                        {
                            logLine("[F1城池] ✗ 进本二次超时 → 关面板重试");
                            zcCloseAttackPanel();
                            zcSetState(ZC_RETRY);
                        }
                    }
                    break;

                case ZC_FIGHT:
                    // 自动确认「获得战斗奖励」面板
                    if (zcAutoConfirmEvaluate())
                    {
                        if (!_zcEvaluateAuto)
                        {
                            _zcEvaluateAuto = true;
                            logLine("[F1城池] ✓ 已自动点击结算确认按钮");
                        }
                    }
                    // 自动放技能
                    if (now - _zcSkillLast >= ZC_SKILL_INTERVAL_MS)
                    {
                        _zcSkillLast = now;
                        zcCastSkills();
                    }
                    if (!inRoom)
                    {
                        _zcRounds++;
                        _zcEvaluateAuto = false;
                        var ware2:Object = zcWare();
                        logLine("[F1城池] ══ 第 " + _zcRounds + " 轮结束　仓库 " + ware2.used + "/" + ware2.cap
                            + (ware2.full ? "（已满→将维护）" : "") + " ══");
                        // 2026-10-25 用户要求：每200轮检查一次异兽营孵蛋
                        if (_zcRounds > 0 && _zcRounds % ZC_EGG_CHECK_INTERVAL == 0 && zcIsHomeMaxLevel())
                        {
                            zcEggManage("第" + _zcRounds + "轮检查");
                        }
                        zcSetState(ZC_COOLDOWN);
                        return;
                    }
                    if (now - _zcSince > ZC_FIGHT_TIMEOUT)
                    {
                        logLine("[F1城池] ✗ 战斗超时（" + (ZC_FIGHT_TIMEOUT / 60000) + "分钟）→ 强制离开副本");
                        zcLeaveInstance();
                        zcSetState(ZC_COOLDOWN);
                    }
                    break;

                case ZC_COOLDOWN:
                    zcAutoConfirmEvaluate();
                    if (inRoom)
                    {
                        return;
                    }
                    // 等加载动画/结算完全退出再开下一轮
                    if (now - _zcSince >= ZC_COOLDOWN_WAIT)
                    {
                        logLine("[F1城池] 冷却结束，刷新数据准备下一轮");
                        zcRequestData();
                        zcSetState(ZC_PREP);
                    }
                    else
                    {
                        _zcMsg = "等待结算/加载完成…（" + (ZC_COOLDOWN_WAIT - (now - _zcSince)) / 1000 + "s）";
                    }
                    break;

                case ZC_RETRY:
                    if (now - _zcSince >= ZC_RETRY_WAIT)
                    {
                        logLine("[F1城池] 重试等待结束，刷新数据");
                        zcRequestData();
                        zcSetState(ZC_PREP);
                    }
                    break;
            }
        }

        // ===== 仓库维护：升级建筑 → 捐献神军营 =====
        private function zcMaintainTick(now:int):void
        {
            var ware:Object;
            switch (_zcMaintainStep)
            {
                case MT_UPGRADE:
                    logLine("[F1城池] ── 维护步骤1/4：尝试升级建筑 ──");
                    var upgradeResult:String = zcTryUpgradeBuildings();
                    logLine("[F1城池] " + upgradeResult);
                    // 2026-10-25 用户要求：主城满级时跳过升级，直接进入捐献
                    if (upgradeResult.indexOf("跳过升级") >= 0)
                    {
                        logLine("[F1城池] 跳过升级等待，直接进入捐献");
                        _zcMaintainStep = MT_DONATE;
                        return;
                    }
                    _zcMaintainStep = MT_WAIT_UPGRADE;
                    _zcSince = now;
                    break;
                case MT_WAIT_UPGRADE:
                    if (now - _zcSince < ZC_MAINTAIN_UPGRADE_WAIT)
                    {
                        _zcMsg = "等待升级回包…";
                        return;
                    }
                    ware = zcWare();
                    logLine("[F1城池] 升级后仓库 " + ware.used + "/" + ware.cap + (ware.full ? "（仍满）" : "（已腾出空间✓）"));
                    if (!ware.full)
                    {
                        logLine("[F1城池] 维护完成，继续征战");
                        zcSetState(ZC_PREP);
                        return;
                    }
                    _zcMaintainStep = MT_DONATE;
                    break;
                case MT_DONATE:
                    logLine("[F1城池] ── 维护步骤2/4：尝试神军营捐献 ──");
                    logLine("[F1城池] " + zcTryGodCampDonate());
                    _zcMaintainStep = MT_WAIT_DONATE;
                    _zcSince = now;
                    break;
                case MT_WAIT_DONATE:
                    if (now - _zcSince < ZC_MAINTAIN_DONATE_WAIT)
                    {
                        _zcMsg = "等待捐献回包…";
                        return;
                    }
                    ware = zcWare();
                    logLine("[F1城池] 捐献后仓库 " + ware.used + "/" + ware.cap + (ware.full ? "（仍满）" : "（已腾出空间✓）"));
                    if (!ware.full)
                    {
                        logLine("[F1城池] 维护完成，继续征战");
                        zcSetState(ZC_PREP);
                        return;
                    }
                    _zcMaintainStep = MT_FINAL;
                    break;
                case MT_FINAL:
                    logLine("[F1城池] ✗ 仓库仍满：升级与捐献都无法腾出空间 → 停止征战");
                    zcStop("仓库已满且无法通过升级/捐献腾出空间，请手动处理");
                    break;
            }
        }

        // 优先主城(1)/仓库(4)；都到25级后升产粮(3)/采石(2)
        // 2026-10-25 用户要求：主城达到25级时跳过升级逻辑，直接继续刷图
        private function zcTryUpgradeBuildings():String
        {
            try
            {
                var kdcI:* = zcKdc();
                var km:* = def("func.kingdom.KingdomModule");
                if (!kdcI || !km)
                {
                    return "升级模块未加载";
                }
                var lvHome:int = int(kdcI["getBuildingLevel"](1));
                // 主城达到25级时跳过升级（用户要求一直刷图）
                if (lvHome >= ZC_BUILDING_MAX)
                {
                    logLine("[F1城池] 主城已达" + ZC_BUILDING_MAX + "级，跳过升级，继续征战");
                    return "主城已满级，跳过升级";
                }
                var lvStore:int = int(kdcI["getBuildingLevel"](4));
                var order:Array = [1, 4];
                if (lvHome >= ZC_BUILDING_MAX && lvStore >= ZC_BUILDING_MAX)
                {
                    order = [3, 2];
                    logLine("[F1城池] 主城/仓库已满" + ZC_BUILDING_MAX + "级，改为升产粮坊(3)/采石场(2)"
                        + "（当前 产粮=" + int(kdcI["getBuildingLevel"](3))
                        + " 采石=" + int(kdcI["getBuildingLevel"](2)) + "）");
                }
                else
                {
                    logLine("[F1城池] 升级优先级：主城(Lv" + lvHome + ")/仓库(Lv" + lvStore + ")");
                }
                var names:Object = { 1: "主城", 2: "采石场", 3: "产粮坊", 4: "仓库" };
                var results:Array = [];
                for (var i:int = 0; i < order.length; i++)
                {
                    var bid:int = int(order[i]);
                    var lv:int = int(kdcI["getBuildingLevel"](bid));
                    if (lv >= ZC_BUILDING_MAX)
                    {
                        results.push(names[bid] + "已满" + ZC_BUILDING_MAX + "级");
                        continue;
                    }
                    var code:int = int(kdcI["checkCanLevelUp"](bid));
                    if (code == 0)
                    {
                        var ok:Boolean = Boolean(km["getInstance"]()["requestLevelUp"](bid));
                        results.push(names[bid] + " Lv" + lv + "→" + (lv + 1) + (ok ? " 已发升级" : " 发送失败"));
                    }
                    else
                    {
                        results.push(names[bid] + " Lv" + lv + " 不可升级(code=" + code + ")");
                    }
                }
                return "升级结果：" + results.join("；");
            }
            catch (err:Error)
            {
                return "升级异常：" + err.message;
            }
            return "升级异常：未知";
        }

        // 捐献多余石料/肉块给神军营（1贡献=1石/肉，神军石1=2000贡献，日上限5000）
        private function zcTryGodCampDonate():String
        {
            try
            {
                var gc:* = def("func.barracks.godCamp.GodCampControl");
                var gs:* = def("func.barracks.protocal.GodCampSend");
                var kdcI:* = zcKdc();
                if (!gc || !gs || !kdcI)
                {
                    return "神军营模块未加载（未加入军营则无法捐献）";
                }
                var funcData:* = gc["getInstance"]()["godCampFuncData"];
                if (!funcData)
                {
                    return "未查询到军营数据（可能未加入神军营）";
                }
                var member:* = funcData["myMemberData"];
                if (!member)
                {
                    return "军营成员数据未加载";
                }
                var donateToday:int = int(member["donateToday"]);
                var remain:int = ZC_GODCAMP_DAILY - donateToday;
                if (remain <= 0)
                {
                    return "今日贡献已达上限（" + donateToday + "/" + ZC_GODCAMP_DAILY + "）";
                }
                var stone:int = int(kdcI["getRealResNumByType"](33));
                var food:int = int(kdcI["getRealResNumByType"](34));
                var god:int = int(kdcI["getRealResNumByType"](36));
                var ware:Object = zcWare();
                var freeNeeded:int = int(ware.used) - int(ware.cap) + 600;
                if (freeNeeded < 100)
                {
                    freeNeeded = 100;
                }
                // 保留最低肉块（征战还要用）
                var foodAvail:int = food - ZC_DONATE_KEEP_FOOD;
                if (foodAvail < 0)
                {
                    foodAvail = 0;
                }
                var n33:int = Math.min(stone, freeNeeded, remain);
                var n34:int = Math.min(foodAvail, freeNeeded - n33, remain - n33);
                if (n33 < 1 && n34 < 1)
                {
                    return "无可捐献（石=" + stone + " 肉=" + food + " 剩余贡献额度=" + remain + "）";
                }
                gs["request_barracks_donate"](n33, n34, 0);
                return "已发捐献：石料" + n33 + " 肉块" + n34
                    + "（今日贡献 " + donateToday + " + " + (n33 + n34) + "，额度余 " + (remain - n33 - n34) + "）";
            }
            catch (err:Error)
            {
                return "捐献异常：" + err.message;
            }
            return "捐献异常：未知";
        }

        // ===== 战斗内自动放技能（模拟按键，走游戏全部校验）=====
        // F1 城池征战：先喂给共用刷图核心；核心扫不到目标时退回原来的全技能快按
        private function zcCastSkills():void
        {
            var now:int = getTimer();
            var f:FarmFight = farm();
            if (aiOwnsCombat())
            {
                // F11 开启 AI 托管：本地完全让位，由 aiTick 每 100ms 驱动模型
                f.standby("AI托管战斗");
                aiScriptWatch("F1 城池征战", now, f.nearest);
                return;
            }
            f.kick(now, _tmPortalId, _tmPortalFrom28724);
            // 已注册武魂完全交给同一策略；无目标时也不能用全技能兜底打断蓄力/误按 U。
            if (f.usesSoulStrategy || f.nearest)
            {
                _tmCharging = f.charging;
                return;
            }
            try
            {
                var kc:* = def("control.KeyControl");
                if (!kc)
                {
                    return;
                }
                var keys:Array = [
                    int(kc["gAttack_Code"]),
                    int(kc["gAttack_1Code"]),
                    int(kc["gAttack_2Code"]),
                    int(kc["gAttack_3Code"]),
                    int(kc["gAttack_4Code"]),
                    int(kc["gAttack_5Code"]),
                    int(kc["gAttack_6Code"])
                ];
                for (var i:int = 0; i < keys.length; i++)
                {
                    var k:int = int(keys[i]);
                    if (k > 0)
                    {
                        kc["doKeyDown"](k);
                        kc["doKeyUp"](k);
                    }
                }
            }
            catch (err:Error)
            {
            }
        }

        // ===== 自动确认「获得战斗奖励」结算面板 =====
        private function zcAutoConfirmEvaluate():Boolean
        {
            try
            {
                var cls:* = def("func.kingdom.kingdomAttack.KingdomAttackEvaluate");
                if (!cls || !stage)
                {
                    return false;
                }
                var p:* = zcFindChild(stage, cls);
                if (!p)
                {
                    return false;
                }
                // 优先找确认按钮 fla_btnClose 派发点击（等效 onConfirmClick → leaveInstance）
                var btn:* = zcFindChildByName(p as DisplayObjectContainer, "fla_btnClose");
                if (btn)
                {
                    btn.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true, false, 0, 0, null, false, false, false, false, 1));
                    return true;
                }
                // 兜底：windowClose + 自己发 leaveInstance
                logLine("[F1城池] 结算面板在但找不到确认按钮 → windowClose+leaveInstance 兜底");
                try
                {
                    p["windowClose"]();
                }
                catch (e1:Error)
                {
                }
                zcLeaveInstance();
                return true;
            }
            catch (err:Error)
            {
            }
            return false;
        }

        // ===== 停止条件（仓库满不再直接停，改走维护）=====
        private function zcCheckStop():String
        {
            try
            {
                var gdc:* = def("data.GameData");
                var me:* = gdc ? gdc["me"] : null;
                if (!me)
                {
                    return "未进入游戏";
                }
                if (int(me["country"]) == 0)
                {
                    return "未加入国家（请先点主城选择国家）";
                }
                try
                {
                    var sm:* = def("data.soul.SoulModel");
                    var sid:int = int(sm["getInstance"]()["getCurSoulId"]());
                    var soul:* = sm["getInstance"]()["getSoul"](sid);
                    if (soul && soul["ball"]
                        && (Boolean(soul["ball"]["stagePayOver"]) || Boolean(soul["ball"]["veteranOver"])))
                    {
                        return "出战武魂已过期，请续期后再征战";
                    }
                }
                catch (e1:Error)
                {
                }
                var kdcI:* = zcKdc();
                if (!kdcI)
                {
                    return "城池数据未加载（请先进一次城池）";
                }
                var food:int = int(kdcI["getRealResNumByType"](34));
                var need:int = zcAttackFood();
                if (food < need)
                {
                    return "征战所需肉块不足（" + food + "/" + need + "），请自行补充后再开";
                }
            }
            catch (err:Error)
            {
                return "检查失败：" + err.message;
            }
            return null;
        }

        // ===== 数据辅助 =====
        private function zcWare():Object
        {
            var o:Object = { used: 0, cap: 0, full: false, ok: false };
            try
            {
                var kdcI:* = zcKdc();
                if (!kdcI)
                {
                    return o;
                }
                var stone:int = int(kdcI["getRealResNumByType"](33));
                var food:int = int(kdcI["getRealResNumByType"](34));
                var bar:int = int(kdcI["getRealResNumByType"](36));
                var store:* = kdcI["getBuildingData"](4);
                var cap:int = store ? int(store["currentStorage"]) : 0;
                o.used = stone + food + bar;
                o.cap = cap;
                o.full = cap > 0 && int(o.used) >= cap;
                o.ok = cap > 0;
            }
            catch (err:Error)
            {
            }
            return o;
        }

        private function zcKdc():*
        {
            try
            {
                var kdc:* = def("func.kingdom.data.KingdomDataControl");
                return kdc ? kdc["getInstance"]() : null;
            }
            catch (err:Error)
            {
            }
            return null;
        }

        private function zcWall():*
        {
            try
            {
                var kdcI:* = zcKdc();
                return kdcI ? kdcI["getBuildingData"](6) : null;
            }
            catch (err:Error)
            {
            }
            return null;
        }

        private function zcWallDuration():int
        {
            var w:* = zcWall();
            return w ? int(w["duration"]) : -1;
        }

        private function zcAttackFood():int
        {
            var w:* = zcWall();
            return w ? int(int(w["level"]) * 20) : 0;
        }

        private function zcMyId():int
        {
            try
            {
                var gdc:* = def("data.GameData");
                return gdc ? int(gdc["g_id"]) : 0;
            }
            catch (err:Error)
            {
            }
            return 0;
        }

        private function zcIsInRoom():Boolean
        {
            try
            {
                var rc:* = def("control.room.RoomControl");
                return rc ? Boolean(rc["getInstance"]()["isInRoom"]) : false;
            }
            catch (err:Error)
            {
            }
            return false;
        }

        private function zcRequestData():void
        {
            try
            {
                var ks:* = def("net.protocol.kingdom.KingdomSend");
                if (ks)
                {
                    ks["requestAllData"](zcMyId());
                    logLine("[F1城池] 已请求城池全量数据(30466)");
                }
            }
            catch (err:Error)
            {
                logLine("[F1城池] 请求城池数据失败：" + err.message);
            }
        }

        // 等同点城池底部「征战」；先关一遍面板重置 m_isInLife，否则第二轮不会自动 startSearch
        private function zcStartSearch():Boolean
        {
            try
            {
                var hadPanel:Boolean = zcFindAttackPanel() != null;
                zcCloseAttackPanel();
                if (hadPanel)
                {
                    logLine("[F1城池] 开战前面板已存在 → 先 windowClose 重置 m_isInLife");
                }
                var kac:* = def("func.kingdom.kingdomAttack.KingdomAttackControl");
                if (!kac)
                {
                    return false;
                }
                kac["getInstance"]()["openMainPanel"]();
                return true;
            }
            catch (err:Error)
            {
                logLine("[F1城池] 打开征战界面异常：" + err.message);
                return false;
            }
            return false;
        }

        private function zcDoChallenge():void
        {
            try
            {
                var rc:* = def("control.room.RoomControl");
                if (rc)
                {
                    rc["getInstance"]()["requestAccessToOnePass"](ZC_PASS_ID);
                    logLine("[F1城池] 已发 requestAccessToOnePass(" + ZC_PASS_ID + ")");
                }
            }
            catch (err:Error)
            {
                logLine("[F1城池] 发起挑战失败：" + err.message);
            }
        }

        private function zcLeaveInstance():void
        {
            try
            {
                var send:* = def("net.protocol.map.Send");
                if (send)
                {
                    send["leaveInstance"]();
                    logLine("[F1城池] 已发 leaveInstance 离开副本");
                }
            }
            catch (err:Error)
            {
                logLine("[F1城池] 离开副本失败：" + err.message);
            }
        }

        private function zcStartRepair():Boolean
        {
            try
            {
                var wall:* = zcWall();
                var kdcI:* = zcKdc();
                if (!wall || !kdcI)
                {
                    return false;
                }
                var dur:int = int(wall["duration"]);
                var stone:int = int(kdcI["getRealResNumByType"](33));
                if (stone < 10)
                {
                    logLine("[F1城池] 城墙耐久 " + dur + "% 需维修，但石料不足（" + stone + "），跳过");
                    return false;
                }
                var per10:int = 0;
                try
                {
                    var kwc:* = def("func.kingdom.data.KingdomWallConfigData");
                    var item:* = kwc["getInstance"]()["getItem"](int(wall["level"]));
                    per10 = item ? int(item["durationPer10"]) : 0;
                }
                catch (e1:Error)
                {
                }
                if (per10 <= 0)
                {
                    per10 = 5;
                }
                var need:int = Math.ceil((100 - dur) / per10) * 10;
                var donateNum:int = need;
                if (donateNum > stone)
                {
                    donateNum = int(stone / 10) * 10;
                }
                if (donateNum < 10)
                {
                    return false;
                }
                var ks:* = def("net.protocol.kingdom.KingdomSend");
                if (!ks)
                {
                    return false;
                }
                _zcDonateRet = -9999;
                ks["requestUnifyDonate"](donateNum);
                logLine("[F1城池] 自动维修城墙：耐久 " + dur + "% → 捐赠石料 " + donateNum
                    + "（约 +" + int(donateNum / 10 * per10) + "%）");
                return true;
            }
            catch (err:Error)
            {
                logLine("[F1城池] 维修城墙异常：" + err.message);
                return false;
            }
            return false;
        }

        private function zcStop(msg:String):void
        {
            _zcOn = false;
            if (_zcTickId >= 0)
            {
                clearInterval(_zcTickId);
                _zcTickId = -1;
            }
            zcCloseAttackPanel();
            zcSetState(ZC_OFF);
            if (_farm) _farm.reset();
            JChainBridge.clear();
            if (_zcJChainAuto && _jChain && _jChain.isEnabled) _jChain.toggleEnabled();
            _zcJChainAuto = false;
            _zcEggInitDone = false;  // 下次启动时重新检查孵蛋
            _zcMsg = "已停止：" + msg;
            logLine("[F1城池] 城池征战停止：" + msg);
            hudUpdate();
        }

        // ===== 协议旁听 =====
        private function zcInstallHooks():void
        {
            if (_zcHooked)
            {
                return;
            }
            logLine("[F1城池] 协议钩子：30509=" + hookProto(30509, onZcMatchData)
                + " 30501=" + hookProto(30501, onZcUnifyRet)
                + " 30481=" + hookProto(30481, onZcDonateRes)
                + " 30469=" + hookProto(30469, onZcUpgradeRes)
                + " 30525=" + hookProto(30525, onZcGodCampRet));
            _zcHooked = true;
        }

        // 30509 匹配数据：int ret, unsignedInt pid, …
        private function onZcMatchData(b:*):void
        {
            var peek:Array = zcPeek(b, 2);
            var ret:int = int(peek[0]);
            var pid:int = int(peek[1]);
            if (_zcOn)
            {
                logLine("[F1城池] ◀ 30509 匹配回包 ret=" + ret + " pid=" + pid
                    + " 我的id=" + zcMyId() + " 状态=" + zcStateName());
                if (_zcState == ZC_SEARCH)
                {
                    _zcMatchPid = pid;
                    _zcGotMatch = true;
                }
            }
        }

        // 30501 城池通用错误码
        private function onZcUnifyRet(b:*):void
        {
            if (!_zcOn)
            {
                return;
            }
            var peek:Array = zcPeek(b, 1);
            var ret:int = int(peek[0]);
            logLine("[F1城池] ◀ 30501 城池回包 ret=" + ret + " 状态=" + zcStateName());
            if (ret == -29)
            {
                logLine("[F1城池] 服务端：资源仓库满(-29) → 进入维护（升级/捐献）");
                zcCloseAttackPanel();
                zcSetState(ZC_MAINTAIN);
                return;
            }
            if (_zcState != ZC_SEARCH && _zcState != ZC_CHALLENGE)
            {
                return;
            }
            if (ret == -30)
            {
                logLine("[F1城池] 服务端：征战匹配失败(-30) → 关面板重试");
                zcCloseAttackPanel();
                zcSetState(ZC_RETRY);
            }
            else if (ret == -31)
            {
                logLine("[F1城池] 服务端：耐久值过低(-31) → 关面板重试");
                zcCloseAttackPanel();
                zcSetState(ZC_RETRY);
            }
            else if (ret == -15)
            {
                zcStop("服务端返回资源满(-15)，停止征战");
            }
            else if (ret == -16)
            {
                zcStop("服务端返回资源不足(-16)，停止征战");
            }
        }

        // 30481 城墙维修捐赠回包
        private function onZcDonateRes(b:*):void
        {
            if (!_zcOn)
            {
                return;
            }
            var peek:Array = zcPeek(b, 1);
            _zcDonateRet = int(peek[0]);
            logLine("[F1城池] ◀ 30481 修墙捐赠回包 ret=" + _zcDonateRet);
        }

        // 30469 建筑升级回包：int result, unsignedInt id
        private function onZcUpgradeRes(b:*):void
        {
            if (!_zcOn)
            {
                return;
            }
            var peek:Array = zcPeek(b, 2);
            _zcUpgradeRet = int(peek[0]);
            logLine("[F1城池] ◀ 30469 升级回包 result=" + _zcUpgradeRet + " id=" + int(peek[1])
                + (_zcUpgradeRet == 1 ? " ✓成功" : " ✗失败"));
        }

        // 30525 军营通用回包：int opType, int result, …（opType5=捐献）
        private function onZcGodCampRet(b:*):void
        {
            if (!_zcOn)
            {
                return;
            }
            var peek:Array = zcPeek(b, 2);
            var opType:int = int(peek[0]);
            var result:int = int(peek[1]);
            _zcGodCampRet = result;
            if (opType == 5)
            {
                logLine("[F1城池] ◀ 30525 军营捐献回包 opType=" + opType + " result=" + result
                    + (result == 1 ? " ✓捐献成功" : " ✗失败"));
            }
        }

        // ===== 字节窥探 / 协议包装 =====
        private function zcPeek(b:*, n:int):Array
        {
            var out:Array = [];
            var pos:int = -1;
            var i:int = 0;
            try
            {
                pos = int(b["position"]);
                for (i = 0; i < n; i++)
                {
                    out.push(int(b["readInt"]()));
                }
                b["position"] = pos;
            }
            catch (err:Error)
            {
                try
                {
                    if (pos >= 0)
                    {
                        b["position"] = pos;
                    }
                }
                catch (err2:Error)
                {
                }
            }
            while (out.length < n)
            {
                out.push(0);
            }
            return out;
        }

        // ===== 面板查找 / 关闭 / 按钮点击 =====
        private function zcFindAttackPanel():*
        {
            try
            {
                var cls:* = def("func.kingdom.kingdomAttack.KingdomAttackPanel");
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

        private function zcFindChild(root:DisplayObjectContainer, cls:*):*
        {
            if (!root)
            {
                return null;
            }
            if (root is cls)
            {
                return root;
            }
            var n:int = root.numChildren;
            for (var i:int = 0; i < n; i++)
            {
                var c:DisplayObject = root.getChildAt(i);
                var hit:* = zcFindChild(c as DisplayObjectContainer, cls);
                if (hit)
                {
                    return hit;
                }
            }
            return null;
        }

        private function zcFindChildByName(root:DisplayObjectContainer, name:String):DisplayObject
        {
            if (!root)
            {
                return null;
            }
            if (root.name == name)
            {
                return root;
            }
            var n:int = root.numChildren;
            for (var i:int = 0; i < n; i++)
            {
                var c:DisplayObject = root.getChildAt(i);
                if (c.name == name)
                {
                    return c;
                }
                if (c is DisplayObjectContainer)
                {
                    var hit:DisplayObject = zcFindChildByName(c as DisplayObjectContainer, name);
                    if (hit)
                    {
                        return hit;
                    }
                }
            }
            return null;
        }

        // 点征战面板上的具名按钮（如 fla_btnContinue=继续寻找）
        private function zcClickAttackBtn(btnName:String):Boolean
        {
            try
            {
                var p:* = zcFindAttackPanel();
                if (!p)
                {
                    return false;
                }
                var btn:* = zcFindChildByName(p as DisplayObjectContainer, btnName);
                if (!btn)
                {
                    return false;
                }
                btn.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true, false, 0, 0, null, false, false, false, false, 1));
                return true;
            }
            catch (err:Error)
            {
            }
            return false;
        }

        private function zcCloseAttackPanel():void
        {
            try
            {
                var p:* = zcFindAttackPanel();
                if (p)
                {
                    p["windowClose"]();
                    logLine("[F1城池] 已 windowClose 征战面板（重置 m_isInLife）");
                }
            }
            catch (err:Error)
            {
            }
        }

        // ===== 异兽营孵蛋管理（2026-10-25 用户要求）=====
        // 主城25级时：启动检查两个孵蛋池(103太清/104太虚)
        // - 空池 → 设置孵化（从背包装蛋）
        // - 孵化完成 → 开蛋收蛋
        // - 孵化中 → 不关心
        // 检查频率：启动时 + 每200轮

        // 检查主城是否25级
        private function zcIsHomeMaxLevel():Boolean
        {
            var result:Boolean = false;
            try
            {
                var kdcI:* = zcKdc();
                if (kdcI)
                {
                    var lvHome:int = int(kdcI["getBuildingLevel"](1));
                    result = lvHome >= ZC_BUILDING_MAX;
                }
            }
            catch (err:Error)
            {
            }
            return result;
        }

        // 孵蛋管理入口
        private function zcEggManage(source:String):void
        {
            logLine("[F1城池] ━━━ 异兽营孵蛋管理（" + source + "）━━━");
            // 刷新异兽营背包数据
            zcEggRequestBagData();
            // 检查两个孵蛋池
            zcEggCheckPond(103);
            zcEggCheckPond(104);
        }

        // 请求异兽营背包数据
        private function zcEggRequestBagData():void
        {
            try
            {
                var send:* = def("newFunc.animalCamp.AnimalCampSend");
                if (send)
                {
                    send["requestBeastBagAllData"]();
                    logLine("[F1城池] 已请求异兽营背包数据");
                }
            }
            catch (err:Error)
            {
                logLine("[F1城池] 请求异兽营背包数据失败：" + err.message);
            }
        }

        // 检查单个孵蛋池
        private function zcEggCheckPond(buildingId:int):void
        {
            try
            {
                var acc:* = def("newFunc.animalCamp.AnimalCampDataControl");
                if (!acc) return;
                var inst:* = acc["getInstance"]();
                if (!inst) return;
                var chiData:Array = inst["getChiData"](buildingId);

                if (chiData == null || chiData[0] == 0)
                {
                    // 空池 → 尝试放蛋
                    logLine("[F1城池] 孵蛋池" + buildingId + " 为空 → 尝试设置孵化");
                    var specId:int = zcEggGetFreeSpecId();
                    if (specId > 0)
                    {
                        zcEggPlace(buildingId, specId);
                    }
                    else
                    {
                        logLine("[F1城池] 孵蛋池" + buildingId + " 背包无蛋可用");
                    }
                }
                else if (chiData[1] > 0)
                {
                    // 有蛋，检查是否孵化完成
                    var timeFn:Function = inst["getTime"];
                    var remaining:int = timeFn(chiData[1]);
                    if (remaining <= 0)
                    {
                        // 孵化完成 → 开蛋收蛋，然后立即重新孵化
                        logLine("[F1城池] 孵蛋池" + buildingId + " 孵化完成 → 开蛋收蛋");
                        zcEggClaim(buildingId);
                        // 开蛋后立即尝试放新蛋（服务器会顺序处理）
                        var newSpecId:int = zcEggGetFreeSpecId();
                        if (newSpecId > 0)
                        {
                            logLine("[F1城池] 孵蛋池" + buildingId + " 开蛋后设置新蛋孵化");
                            zcEggPlace(buildingId, newSpecId);
                        }
                        else
                        {
                            logLine("[F1城池] 孵蛋池" + buildingId + " 开蛋后无新蛋可用");
                        }
                    }
                    else
                    {
                        // 孵化中 → 不关心
                        logLine("[F1城池] 孵蛋池" + buildingId + " 孵化中（剩余 " + remaining + "s）→ 跳过");
                    }
                }
                else
                {
                    // 有蛋但时间为0 → 视为空池
                    logLine("[F1城池] 孵蛋池" + buildingId + " 异常状态（有蛋无时间）→ 尝试放蛋");
                    var specId2:int = zcEggGetFreeSpecId();
                    if (specId2 > 0)
                    {
                        zcEggPlace(buildingId, specId2);
                    }
                }
            }
            catch (err:Error)
            {
                logLine("[F1城池] 检查孵蛋池" + buildingId + "异常：" + err.message);
            }
        }

        // 从背包装找一个可用的蛋，返回specId；无蛋返回0
        private function zcEggGetFreeSpecId():int
        {
            try
            {
                var acc:* = def("newFunc.animalCamp.AnimalCampDataControl");
                if (!acc) return 0;
                var inst:* = acc["getInstance"]();
                if (!inst) return 0;
                var eggBag:Array = inst["g_eggBag"];
                if (eggBag == null || eggBag.length == 0)
                {
                    return 0;
                }
                for (var i:int = 0; i < eggBag.length; i++)
                {
                    var egg:* = eggBag[i];
                    if (egg && int(egg["curHeapNum"]) > 0)
                    {
                        var specId:int = int(egg["specId"]);
                        if (specId > 0)
                        {
                            return specId;
                        }
                    }
                }
            }
            catch (err:Error)
            {
            }
            return 0;
        }

        // 放蛋到孵蛋池
        private function zcEggPlace(buildingId:int, specId:int):void
        {
            try
            {
                var send:* = def("newFunc.animalCamp.AnimalCampSend");
                if (send)
                {
                    send["requestUnifyBeastSetProd"](buildingId, specId);
                    logLine("[F1城池] 孵蛋池" + buildingId + " 已发送放蛋请求（specId=" + specId + "）");
                }
            }
            catch (err:Error)
            {
                logLine("[F1城池] 孵蛋池" + buildingId + " 放蛋失败：" + err.message);
            }
        }

        // 开蛋收蛋
        private function zcEggClaim(buildingId:int):void
        {
            try
            {
                var send:* = def("newFunc.animalCamp.AnimalCampSend");
                if (send)
                {
                    send["requestUnifyBeastRetriveProd"](buildingId);
                    logLine("[F1城池] 孵蛋池" + buildingId + " 已发送开蛋请求");
                }
            }
            catch (err:Error)
            {
                logLine("[F1城池] 孵蛋池" + buildingId + " 开蛋失败：" + err.message);
            }
        }
