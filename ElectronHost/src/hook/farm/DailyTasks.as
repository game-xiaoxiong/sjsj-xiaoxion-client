        // ================================================================
        // 日常任务自动完成（赠心后、所选副本前执行）—— Hook.as 的片段文件。
        // 由 Hook.as 中的 include "farm/DailyTasks.as"; 在编译期内联进 Hook 类。
        //
        // 2026-11-07 重建：旧 farm/DailyActivities.as（2026-10-24 删除）因"不够完善"
        // 被移除，本版针对旧版缺陷重写：
        //   - 纯协议调用优先，不再猜 UI 按钮名（旧版大量 fla_btnXxx 猜测落空）；
        //   - 修正物品ID（魂力品质实际用 COST_ITEM[0]=12251，旧版写 12244 是错的）；
        //   - 修掉状态机卡死 bug（旧版 case 3/5 的 dailyActNext 被注释吞掉，永久挂起）；
        //   - 每个活动有独立超时 + 全程看门狗，失败即跳过并记录原因，永不卡死；
        //   - 按 MedalModel.AchieveSortList 的 fin==0（已达成）跳过已完成任务；
        //   - 过关斩将/躲猫猫(猎魂) 复用 F3 的 FarmFight 战斗核心，不改战斗脚本。
        //
        // 状态: 0=off 1=魂力品质 2=技能灵炼 3=煮酒答题 4=研习心法
        //       5=卧龙塔GP扫荡 6=过关斩将(真实进本) 7=躲猫猫(含猎魂) 8=领奖 9=完成
        // ================================================================

        // 2026-11-29 UI 开关：null=全部 8 项；否则只执行选中的状态编号。
        public static var enabledStates:Object = null;
        public static function setEnabledStates(states:Array):void
        {
            // null = 全部；空数组 = 一项都不做。
            if (!states) { enabledStates = null; return; }
            var o:Object = {};
            for each (var s:int in states) o[s] = true;
            enabledStates = o;
        }

        private var _dtOn:Boolean = false;
        private var _dtState:int = 0;
        private var _dtSub:int = 0;
        private var _dtTimer:int = -1;
        private var _dtSince:int = 0;
        private var _dtStartAt:int = 0;
        private var _dtData:Object = {};
        private var _dtAgentReply:Object = {};
        private var _dtStandalone:String = "";
        private var _dtStandaloneSuccess:Boolean = false;
        private var _dtDiagMode:String = "idle";
        private var _dtDiagPhase:String = "未运行";
        private var _dtDiagQuestion:int = 0;
        private var _dtDiagCorrect:int = 0;
        private var _dtDiagTotal:int = 15;
        private var _dtDiagLast:String = "";
        private var _dtPassId:int = 0;          // 当前战斗副本（过关斩将/猎魂）
        private var _dtCombat:FarmFight;        // 战斗引用（复用 farm() 共享核心）
        private var _dtHookRewardInfo:Object = null;   // 5434 奖励回包钩子 {original, wrapper}
        private var _dtHookKillOneInfo:Object = null;  // 5430 击杀确认回包钩子 {original, wrapper}
        private var _dtConquerDumped:Boolean = false;  // 调试：已枚举过关斩将类方法
        private var _dtQuizLearning:QuizLearnState = new QuizLearnState();

        // 安全取单例：模块未加载返回 null 而非抛异常。
        private function dtSafeInstance(name:String):*
        {
            var cls:* = def(name);
            return cls ? cls["getInstance"]() : null;
        }

        // 背包物品数量。
        private function dtItemCount(itemId:int):int
        {
            try
            {
                var bc:* = dtSafeInstance("control.data.DataBackpackControl");
                if (bc && "getCountBySubType" in bc)
                    return int(bc["getCountBySubType"](itemId));
            }
            catch (e:Error) { }
            return 0;
        }

        // 日常任务是否已达成（fin==0）。AchieveSortList 未加载或未找到关键词时返回 false（按未完成处理）。
        private function dtTaskDone(keywords:Array):Boolean
        {
            var result:Boolean = false;
            try
            {
                var mm:* = dtSafeInstance("data.medal.MedalModel");
                var list:* = mm ? mm["AchieveSortList"] : null;
                if (list)
                {
                    var n:int = int(list.length);
                    for (var i:int = 0; i < n; i++)
                    {
                        var d:* = list[i];
                        var nm:String = String(d["name"] || "");
                        for (var j:int = 0; j < keywords.length; j++)
                        {
                            if (nm.indexOf(String(keywords[j])) >= 0)
                            {
                                result = int(d["fin"]) == 0;
                                return result;
                            }
                        }
                    }
                }
            }
            catch (e:Error) { }
            return result;
        }

        // 取当前出战魂之外的"备战席"武魂（按 slotId 从大到小），满足最低等级者优先。
        private function dtPickBenchSoul(minLv:int):*
        {
            try
            {
                var sm:* = dtSafeInstance("data.soul.SoulModel");
                if (!sm) return null;
                var dic:* = sm["getSoulDic"]();
                if (!dic) return null;
                var gd:* = def("data.GameData");
                var curSlot:int = gd && gd["me"] ? int(gd["me"]["slotID"]) : -1;
                var arr:Array = [];
                for (var key:* in dic)
                {
                    if (int(key) == curSlot) continue;      // 跳过当前出战魂
                    arr.push({k:int(key), v:dic[key]});
                }
                if (arr.length == 0) return null;
                arr.sort(function(a:Object, b:Object):int { return a.k - b.k; });
                // 从最大的 slotId 往回找满足等级的（"备战席最后一个"优先）。
                for (var i:int = arr.length - 1; i >= 0; i--)
                {
                    var s:* = arr[i].v;
                    var lv:int = 0;
                    try { lv = int(s["ball"]["soulBallLv"]); } catch (e:Error) { }
                    if (lv >= minLv) return s;
                }
                return arr[arr.length - 1].v;               // 全不满足则回退最后一个
            }
            catch (e:Error) { return null; }
        }

        // 当前武魂的技能灵炼默认材料索引（初级=最低级）。
        private function dtLingLianBoxIndex(soul:*):int
        {
            try
            {
                var info:Array = soul["ball"]["soulSkillEnhanceInfoList"];
                if (info && info.length > 0) return int(info[0][4]);
            }
            catch (e:Error) { }
            return 0;
        }

        // ===== 入口：F3 副本全部完成后调用 =====
        private function dtStart():void
        {
            if (_dtOn) return;
            _dtOn = true;
            _dtStandalone = "";
            _dtStandaloneSuccess = false;
            _dtDiagMode = "daily";
            _dtDiagPhase = "开始日常功能";
            _dtDiagQuestion = 0;
            _dtDiagCorrect = 0;
            _dtDiagTotal = 15;
            _dtDiagLast = "准备依次执行勾选功能";
            _dtState = 1; _dtSub = 0; _dtData = {};
            _dtSince = getTimer(); _dtStartAt = _dtSince;
            _dtPassId = 0;
            // 暂停副本计时器（此时副本阶段尚未启动），保持 _dailyOn=true 让用户仍可中断整轮。
            if (_dailyTimer >= 0) { clearInterval(_dailyTimer); _dailyTimer = -1; }
            dailyReleaseDungeonHooks();               // 副本已全部结束，释放 F3 协议钩子避免干扰战斗
            dtHookReward();                           // 挂 5434 奖励回包（过关斩将自动抽牌）
            dtHookKillOne();                          // 挂 5430 击杀确认（选魂时机）
            _dailyState = "ACT";
            try { _dtCombat = farm(); _dtCombat.reset(); } catch (e:Error) { _dtCombat = null; }
            _dtTimer = setInterval(dtTick, 200);
            logLine("[日常任务] 开始副本前的功能阶段：魂力品质→灵炼→煮酒→心法→卧龙塔→过关斩将→躲猫猫→领奖");
            hudUpdate();
        }

        // 独立测试入口：只跑煮酒答题(状态3)或躲猫猫(状态7)，不启动整套日常/副本队列。
        public function dtStartStandalone(kind:String):void
        {
            if (_dtOn)
            {
                if (_dtStandalone == kind) dtStop("用户停止独立测试：" + kind);
                else logLine("[日常测试] 另一个日常任务正在运行，请先停止后再测试");
                return;
            }
            if (_dailyOn) { dailyStop("切换到独立日常测试"); }
            var gd:* = def("data.GameData");
            if (!gd || !gd["me"] || int(gd["me"]["maxHP"]) <= 0)
            { logLine("[日常测试] 请进入游戏后再启动"); return; }
            _dailyAccount = int(gd["me"]["id"]);
            _dtStandalone = kind;
            _dtStandaloneSuccess = false;
            _dtDiagMode = kind;
            _dtDiagPhase = "启动";
            _dtDiagQuestion = 0;
            _dtDiagCorrect = 0;
            _dtDiagTotal = 15;
            _dtDiagLast = kind == "quiz" ? "煮酒答题单项测试" : "躲猫猫单项测试";
            _dtOn = true;
            _dtState = kind == "quiz" ? 3 : 7;
            _dtSub = 0;
            _dtData = {};
            _dtSince = getTimer();
            _dtStartAt = _dtSince;
            _dtPassId = 0;
            try
            {
                _dtCombat = farm();
                _dtCombat.reset();
            }
            catch (e:Error) { _dtCombat = null; }
            dtHookReward();
            dtHookKillOne();
            _dtTimer = setInterval(dtTick, 200);
            logLine("[日常测试] 单独启动 " + (kind == "quiz" ? "煮酒答题（15题）" : "躲猫猫"));
            hudUpdate();
        }

        // ===== 停止：F3 结束时调用（dailyStop 内兜底） =====
        private function dtStop(reason:String):void
        {
            if (!_dtOn && _dtTimer < 0) return;
            _dtOn = false;
            if (_dtTimer >= 0) clearInterval(_dtTimer);
            _dtTimer = -1;
            if (_dtCombat) { try { _dtCombat.reset(); } catch (e:Error) { } }
            _dtCombat = null;
            dtUnhookReward();                          // 还原 5434 回包
            dtUnhookKillOne();                         // 还原 5430 回包
            _dtState = 0; _dtSub = 0;
            _dtDiagPhase = reason.indexOf("所有") >= 0 ? "已完成" : "已停止";
            _dtDiagLast = reason;
            _dtStandalone = "";
            logLine("[日常任务] " + reason);
            hudUpdate();
        }

        public function dtDiagnostic():String
        {
            function safe(v:String):String { return String(v || "").replace(/~/g, " ").replace(/\|/g, "/"); }
            return safe(_dtDiagMode) + "~" + safe(_dtDiagPhase) + "~" + _dtDiagQuestion
                + "~" + _dtDiagCorrect + "~" + _dtDiagTotal + "~" + safe(_dtDiagLast);
        }

        // ===== 全部完成：收尾并交还 F3 结束流程 =====
        private function dtFinish():void
        {
            var standalone:String = _dtStandalone;
            var standaloneSuccess:Boolean = standalone != "" && _dtStandaloneSuccess;
            var previousPhase:String = _dtDiagPhase;
            var previousLast:String = _dtDiagLast;
            var done:Boolean = standalone != "" ? standaloneSuccess : _dtState >= 9;
            dtStop(done ? "所有日常任务处理完毕" : "日常任务提前结束（状态" + _dtState + "）");
            if (standalone != "")
            {
                _dtStandalone = "";
                _dtStandaloneSuccess = false;
                _dtDiagMode = standalone;
                _dtDiagPhase = standaloneSuccess
                    ? (standalone == "quiz" ? "15题全部完成" : "躲猫猫任务完成")
                    : "测试未完成";
                if (previousPhase && previousPhase != "启动" && previousPhase != "已完成" && previousPhase != "已停止")
                    _dtDiagLast = previousPhase + (previousLast ? "：" + previousLast : "");
                hudUpdate();
                logLine("[日常测试] " + (standalone == "quiz" ? "煮酒答题" : "躲猫猫")
                    + (standaloneSuccess ? " 测试完成" : " 测试未完成") + "；" + _dtDiagLast);
                return;
            }
            dailyTasksFinished(done ? "所有功能已完成" : "功能阶段已结束");
        }

        // game-preload.js 通过登录器本机端口回传本地检索/AI 结果。
        public function dtAgentResult(kind:String, requestId:String, resultJson:String):Boolean
        {
            try
            {
                if (!_dtOn || !requestId) return false;
                var value:Object = JsonCompat.unpack(String(resultJson || "{}"));
                if (!value || value is Array || !(value["ok"] is Boolean))
                    throw new Error("主控板返回格式无效");
                if (kind == "quiz" && String(_dtData.quizRequestId || "") == requestId)
                {
                    _dtData.quizAgentReply = value;
                    _dtDiagPhase = Boolean(value["ok"])
                        ? (String(value["source"] || "") == "local" ? "本地题库命中" : "AI已返回答案")
                        : "主控板未返回答案";
                    _dtDiagLast = Boolean(value["ok"])
                        ? "来源=" + String(value["source"] || "AI") + " 选项=" + int(value["answerIndex"])
                        : String(value["error"] || "未知错误");
                    logLine("[主控板] 煮酒请求返回 request=" + requestId + " ok=" + Boolean(value["ok"])
                        + " source=" + String(value["source"] || "-")
                        + (value["answerIndex"] ? " option=" + int(value["answerIndex"]) : "")
                        + (value["error"] ? " error=" + String(value["error"]) : ""));
                    dtTrace("resolve-result kind=quiz id=" + requestId + " ok=" + Boolean(value["ok"])
                        + " source=" + String(value["source"] || "-")
                        + " option=" + int(value["answerIndex"])
                        + " error=" + String(value["error"] || ""));
                }
                else if (kind == "quiz" && String(_dtData.quizLearnRequestId || "") == requestId)
                {
                    if (!_dtQuizLearning.accept(requestId, value, getTimer())) return false;
                    if (_dtQuizLearning.saved)
                    {
                        _dtData.quizLearned = true;
                        _dtDiagPhase = "答案已写入本地向量库";
                        _dtDiagLast = "第" + _dtDiagQuestion + "题已保存，库内记录数=" + int(value["count"]);
                    }
                    else
                    {
                        _dtData.quizLearnSentAt = getTimer();
                        _dtDiagPhase = "正确答案写库失败";
                        _dtDiagLast = String(value["error"] || "写库失败");
                    }
                    logLine("[主控板] 煮酒答案写库 request=" + requestId + " ok=" + Boolean(value["ok"])
                        + (value["count"] ? " count=" + int(value["count"]) : "")
                        + (value["error"] ? " error=" + String(value["error"]) : ""));
                    dtTrace("learn-result kind=quiz id=" + requestId + " ok=" + Boolean(value["ok"])
                        + " count=" + int(value["count"]) + " error=" + String(value["error"] || ""));
                }
                else if (kind == "hide" && String(_dtData.hideRequestId || "") == requestId)
                {
                    _dtData.hideAgentReply = value;
                    _dtDiagPhase = Boolean(value["ok"])
                        ? (String(value["source"] || "") == "local" ? "躲猫猫本地命中" : "躲猫猫AI已分析")
                        : "躲猫猫分析失败";
                    _dtDiagLast = Boolean(value["ok"])
                        ? String(value["answerText"] || "已获得目标")
                        : String(value["error"] || "未知错误");
                    logLine("[主控板] 躲猫猫请求返回 request=" + requestId + " ok=" + Boolean(value["ok"])
                        + " source=" + String(value["source"] || "-")
                        + (value["error"] ? " error=" + String(value["error"]) : ""));
                    dtTrace("resolve-result kind=hide id=" + requestId + " ok=" + Boolean(value["ok"])
                        + " source=" + String(value["source"] || "-")
                        + " error=" + String(value["error"] || ""));
                }
                else if (kind == "hide" && String(_dtData.hideLearnRequestId || "") == requestId)
                {
                    if (Boolean(value["ok"]))
                    {
                        _dtData.hideLearned = true;
                        _dtDiagPhase = "躲猫猫答案已写入本地向量库";
                        _dtDiagLast = "库内记录数=" + int(value["count"]);
                    }
                    else
                    {
                        _dtData.hideLearnSentAt = getTimer();
                        _dtDiagPhase = "躲猫猫写库失败";
                        _dtDiagLast = String(value["error"] || "写库失败，将重试");
                    }
                    logLine("[主控板] 躲猫猫答案写库 request=" + requestId + " ok=" + Boolean(value["ok"])
                        + (value["count"] ? " count=" + int(value["count"]) : "")
                        + (value["error"] ? " error=" + String(value["error"]) : ""));
                    dtTrace("learn-result kind=hide id=" + requestId + " ok=" + Boolean(value["ok"])
                        + " count=" + int(value["count"]) + " error=" + String(value["error"] || ""));
                }
                else return false;
                return true;
            }
            catch (e:Error)
            {
                var detail:String = "结果解析失败 errorID=" + e.errorID + " " + e.message;
                if (kind == "quiz") _dtQuizLearning.reject(requestId, detail, getTimer());
                _dtDiagPhase = "主控板结果解析失败";
                _dtDiagLast = detail;
                logLine("[主控板] " + detail + " request=" + requestId);
                dtTrace("result-parse-error kind=" + kind + " id=" + requestId + " errorID=" + e.errorID);
                return false;
            }
            return false;
        }

        // ===== 进入下一活动 =====
        private function dtNext():void
        {
            if ((_dtStandalone == "quiz" && _dtState == 3)
                || (_dtStandalone == "catchcat" && _dtState == 7))
            {
                _dtState = 9;
                dtFinish();
                return;
            }
            _dtState++;
            _dtSub = 0;
            _dtSince = getTimer();
            logLine("[日常任务] 进入状态 " + _dtState);
            hudUpdate();
        }

        // ===== 200ms 主循环 =====
        private function dtTick():void
        {
            if (!_dtOn) return;
            try
            {
                var now:int = getTimer();
                // 全程看门狗：30 分钟强制结束，防止任何一步卡死拖住整个 F3。
                if (now - _dtStartAt > 1800000) { logLine("[日常任务] 全程超时(30分钟)，强制结束"); dtFinish(); return; }
                var gd:* = def("data.GameData");
                var me:* = gd ? gd["me"] : null;
                if (!me || int(me["id"]) != _dailyAccount) { dtFinish(); return; }
                // 用户只勾选了部分日常任务：跳过未勾选的状态（9=收尾不跳过）。
                if (!_dtStandalone && enabledStates && _dtState >= 1 && _dtState <= 8 && !enabledStates[_dtState])
                { dtNext(); return; }
                switch (_dtState)
                {
                    case 1: dtSoulQuality(now); break;
                    case 2: dtLingLian(now); break;
                    case 3: dtBonFire(now); break;
                    case 4: dtMental(now); break;
                    case 5: dtWolong(now); break;
                    case 6: dtConquer(now); break;
                    case 7: dtCatchCat(now); break;
                    case 8: dtClaim(now); break;
                    default: dtFinish(); break;
                }
            }
            catch (err:Error)
            {
                logLine("[日常任务异常] " + err.toString() + " stack=" + err.getStackTrace());
                dtNext();
            }
        }

        // ===== 1. 提升魂力品质 1 次 =====
        // 协议 5796 SoulShopSend.requestSoulImproveQuality(slotId, 12251, 1)
        // 材料 12251 = 品质灵丹（COST_ITEM[0] 最低级）；武魂取备战席最后一个。
        private function dtSoulQuality(now:int):void
        {
            if (dtTaskDone(["魂力品质", "品质提升"])) { logLine("[日常任务] 魂力品质：已达成，跳过"); dtNext(); return; }
            if (_dtSub == 0)
            {
                if (dtItemCount(12251) <= 0)
                { logLine("[日常任务] 魂力品质：无品质灵丹(12251)，跳过"); dtNext(); return; }
                var soul:* = dtPickBenchSoul(0);
                if (!soul)
                { logLine("[日常任务] 魂力品质：无可用备战武魂，跳过"); dtNext(); return; }
                _dtData.slotId = int(soul["slotId"]);
                _dtData.sent = false;
                _dtSub = 1; _dtSince = now;
                logLine("[日常任务] 魂力品质：备战武魂 slotId=" + _dtData.slotId + " 材料=12251 数量=1");
            }
            else if (_dtSub == 1)
            {
                try
                {
                    var send:* = def("ui.soul.soulInfo.SoulShopSend");
                    if (send && "requestSoulImproveQuality" in send)
                    {
                        send["requestSoulImproveQuality"](int(_dtData.slotId), 12251, 1);
                        _dtData.sent = true;
                        _dtSub = 2; _dtSince = now;
                        logLine("[日常任务] 魂力品质：协议已发送(5796)");
                    }
                    else { logLine("[日常任务] 魂力品质：接口不可用，跳过"); dtNext(); }
                }
                catch (e:Error) { logLine("[日常任务] 魂力品质异常: " + e.toString()); dtNext(); }
            }
            else if (_dtSub == 2)
            {
                if (dtTaskDone(["魂力品质", "品质提升"]) || now - _dtSince > 8000) dtNext();
            }
        }

        // ===== 2. 技能灵炼 1 次 =====
        // 协议 1614 EnhanceSend.requestLottery(slot, enhanceSkillSlot, 1, boxIndex)
        // 前置：武魂 ball.soulBallLv >= 60；词条槽位 1；材料索引取默认(初级)。
        private function dtLingLian(now:int):void
        {
            if (dtTaskDone(["灵炼"])) { logLine("[日常任务] 灵炼：已达成，跳过"); dtNext(); return; }
            if (_dtSub == 0)
            {
                var soul:* = dtPickBenchSoul(60);
                if (!soul)
                { logLine("[日常任务] 灵炼：无≥60级备战武魂，跳过"); dtNext(); return; }
                _dtData.slot = int(soul["slotId"]);
                _dtData.enhSlot = 1;
                _dtData.boxIndex = dtLingLianBoxIndex(soul);
                _dtSub = 1; _dtSince = now;
                logLine("[日常任务] 灵炼：武魂 slotId=" + _dtData.slot + " 等级≥60 词条槽=1 材料Idx=" + _dtData.boxIndex);
            }
            else if (_dtSub == 1)
            {
                try
                {
                    var send:* = def("ui.newSoulSkill.EnhanceSend");
                    if (send && "requestLottery" in send)
                    {
                        send["requestLottery"](int(_dtData.slot), int(_dtData.enhSlot), 1, int(_dtData.boxIndex));
                        _dtSub = 2; _dtSince = now;
                        logLine("[日常任务] 灵炼：协议已发送(1614)");
                    }
                    else { logLine("[日常任务] 灵炼：接口不可用，跳过"); dtNext(); }
                }
                catch (e:Error) { logLine("[日常任务] 灵炼异常: " + e.toString()); dtNext(); }
            }
            else if (_dtSub == 2)
            {
                if (dtTaskDone(["灵炼"]) || now - _dtSince > 8000) dtNext();
            }
        }

        private function dtRequestMainAgent(kind:String, requestId:String, payload:Object):void
        {
            try
            {
                // kind 单独作为 ExternalInterface 参数，也复制到 JSON body，
                // 这样 HTTP/IPC 两条传输路径都能正确分流 quiz/hide。
                payload["kind"] = kind;
                payload["requestId"] = requestId;
                if (ExternalInterface.available)
                {
                    dtTrace("request kind=" + kind + " action=" + String(payload.action || "resolve")
                        + " id=" + requestId + " questionId=" + int(payload.questionId)
                        + " hideId=" + int(payload.hideId));
                    // SWF11 双向均使用纯 AS3 编解码，不能只兜底发送而遗漏确认解析。
                    var payloadText:String = JsonCompat.pack(payload);
                    if (ExternalInterface.call("mytDailyAgentRequest", payloadText) === false)
                        throw new Error("JS主控板拒绝请求，请检查桥接日志");
                    logLine("[主控板] 已发送" + kind + "请求 request=" + requestId
                        + " action=" + String(payload.action || "resolve"));
                }
                else
                {
                    throw new Error("ExternalInterface 不可用");
                }
            }
            catch (e:Error)
            {
                _dtDiagPhase = "主控板请求失败";
                _dtDiagLast = e.message;
                if (kind == "quiz") _dtQuizLearning.reject(requestId, e.message, getTimer());
                logLine("[主控板] 请求" + kind + "Agent失败: " + e.toString()
                    + " request=" + requestId + " errorID=" + e.errorID + " stack=" + e.getStackTrace());
                dtTrace("request-error kind=" + kind + " id=" + requestId + " errorID=" + e.errorID);
            }
        }

        // 仅记录排错所需的阶段与 ID，不输出题目正文、模型答案或 API Key。
        private function dtTrace(message:String):void
        {
            try
            {
                if (ExternalInterface.available)
                    ExternalInterface.call("mytDailyLog", String(message || "").slice(0, 400));
            }
            catch (e:Error) { }
        }

        private function dtLearnBonfireAnswer(bf:*):void
        {
            // 不再要求 quizSent：迟到答案被丢弃时题目可能已兜底提交或本题已重置，
            // 但服务端判题结果仍然必须写进向量库（这正是旧版"没写进去"的成因之一）。
            if (int(_dtData.quizQuestionId) <= 0) return;
            if (!_dtData.quizLearnRecord)
            {
                if (int(bf["questionId"]) != int(_dtData.quizQuestionId)) return;
                var answerIndex:int = int(bf["answerIndex"]);
                if (answerIndex < 1 || answerIndex > 4) return;
                var choices:Array = _dtData.quizChoices as Array;
                if (!choices || choices.length < answerIndex) return;
                // 题干或选项全空时不写库：这种记录写进去也检索不到，只会污染题库。
                if (String(_dtData.quizQuestion || "").replace(/\s/g, "") == "") return;
                var selectedIndex:int = int(bf["selectAnswerIndex"]);
                _dtData.quizLearnRecord = {
                    action: "learn",
                    kind: "quiz",
                    questionId: int(_dtData.quizQuestionId),
                    question: String(_dtData.quizQuestion || ""),
                    choices: choices,
                    answerIndex: answerIndex,
                    answerText: String(choices[answerIndex - 1]),
                    source: "server"
                };
                if (_dtData.quizCorrectAt <= 0) _dtData.quizCorrectAt = getTimer();
                if (selectedIndex == answerIndex) _dtDiagCorrect++;
                _dtDiagPhase = "服务器已判题，等待本地写入";
                _dtDiagLast = "第" + _dtDiagQuestion + "题正确答案 " + answerIndex
                    + "，所选" + selectedIndex + (selectedIndex == answerIndex ? "（正确）" : "（错误）");
                dtTrace("server-answer questionId=" + int(_dtData.quizQuestionId)
                    + " correctIndex=" + answerIndex + " selectedIndex=" + selectedIndex);
            }
            if (_dtData.quizLearned) return;
            var requestId:String = _dtQuizLearning.next(getTimer());
            if (!requestId) return;
            _dtData.quizLearnRequestId = requestId;
            _dtData.quizLearnSentAt = getTimer();
            _dtDiagPhase = "答案写入本地向量库中";
            dtRequestMainAgent("quiz", requestId, _dtData.quizLearnRecord);
            logLine("[煮酒答题] 正确答案写库请求，题目=" + _dtData.quizQuestionId
                + " attempt=" + _dtQuizLearning.attempts + " request=" + requestId);
        }

        // 提交答题选项（AI/本地命中与随机兜底共用）；source 仅用于日志诊断。
        private function dtSubmitQuizAnswer(selected:int, qid:int, bf:*, now:int, source:String):void
        {
            try
            {
                def("newFunc.bonFire.BonFireSend")["sendBonFireAnswerSelect"](selected, 0);
                _dtData.quizSent = true;
                _dtData.quizSubmittedId = qid;
                _dtData.quizSentAt = now;
                _dtData.answers = int(_dtData.answers) + 1;
                dtTrace("submit questionId=" + qid + " index=" + selected
                    + " progress=" + int(bf["questionIndex"]) + "/15 source=" + source);
                _dtDiagPhase = "答案已提交，等待判题";
                _dtDiagLast = "第" + _dtDiagQuestion + "/15题 来源=" + source + " 选项=" + selected;
                logLine("[日常任务] 煮酒答题：" + source + "选择答案" + selected
                    + " 第" + int(_dtData.answers) + "题");
            }
            catch (answerError:Error)
            {
                logLine("[日常任务] 煮酒答题：提交答案失败 " + answerError.message);
                _dtData.quizSent = false;
            }
        }

        // 兜底：拿不到可用答案时随机选一项，保证流程继续；
        // 正确答案仍由服务端回包写入向量库，所以随机选错也能完成学习闭环。
        private function dtRandomQuizAnswer():int
        {
            return 1 + int(Math.random() * 4);
        }

        // ===== 3. 参与【煮酒答题】 =====
        // 先查主控板本地向量库，未命中再调用选定模型；答案回包后用服务端正确答案学习。
        private function dtBonFire(now:int):void
        {
            var bf:* = dtSafeInstance("newFunc.bonFire.BonFireControl");
            if (!bf) { logLine("[日常任务] 煮酒答题：模块不可用，跳过"); dtNext(); return; }
            if (_dtSub == 1)
            {
                dtLearnBonfireAnswer(bf);
                if (_dtQuizLearning.exhausted)
                {
                    _dtDiagPhase = "答题未完成：答案未确认保存";
                    _dtDiagLast = "题目=" + int(_dtData.quizQuestionId) + "，已尝试"
                        + _dtQuizLearning.attempts + "次；" + _dtQuizLearning.error;
                    logLine("[煮酒答题] " + _dtDiagPhase + " " + _dtDiagLast);
                    dtTrace("learn-exhausted questionId=" + int(_dtData.quizQuestionId));
                    dtNext();
                    return;
                }
            }
            var status:int = 0;
            try { status = int(bf["answerStatus"]); } catch (e:Error) { }
            if (_dtSub == 0)
            {
                _dtDiagPhase = "启动煮酒答题";
                _dtDiagLast = "请求开启答题";
                try
                {
                    var send:* = def("newFunc.bonFire.BonFireSend");
                    if (send && "sendBonFireAnswerSelect" in send)
                    {
                        send["sendBonFireAnswerSelect"](0, 1);      // 开启答题
                        logLine("[日常任务] 煮酒答题：已发送开启(0,1)");
                    }
                    else { logLine("[日常任务] 煮酒答题：接口不可用，跳过"); dtNext(); return; }
                }
                catch (e:Error) { logLine("[日常任务] 煮酒答题开启异常: " + e.toString()); }
                _dtData.answers = 0;
                _dtData.quizQuestionId = 0;
                _dtData.quizRequestId = "";
                _dtData.quizAgentReply = null;
                _dtData.quizSent = false;
                _dtData.quizSubmittedId = 0;
                _dtData.quizLearned = false;
                _dtData.quizLearnRecord = null;
                _dtData.quizLearnRequestId = "";
                _dtData.quizLearnSentAt = 0;
                _dtQuizLearning.reset("");
                _dtData.quizNextRequestedId = 0;
                _dtSub = 1; _dtSince = now;
            }
            else if (_dtSub == 1)
            {
                if (status == 3)
                {
                    if (_dtData.quizLearnRecord && !_dtData.quizLearned)
                    {
                        dtLearnBonfireAnswer(bf);
                        _dtDiagPhase = "等待最后一题写入本地向量库";
                        return;
                    }
                    _dtDiagQuestion = 15;
                    _dtDiagPhase = "15题全部完成";
                    _dtDiagLast = "服务端 answerStatus=3";
                    if (_dtStandalone == "quiz") _dtStandaloneSuccess = true;
                    logLine("[日常任务] 煮酒答题：服务端确认完成全部15题");
                    dtNext();
                    return;
                }
                if (status == 2 && _dtData.quizSent
                    && _dtData.quizLearned
                    && now - int(_dtData.quizSentAt) >= 3000
                    && int(_dtData.quizNextRequestedId) != int(_dtData.quizQuestionId))
                {
                    try
                    {
                        def("newFunc.bonFire.BonFireSend")["sendBonFireAnswerData"]();
                        _dtData.quizNextRequestedId = int(_dtData.quizQuestionId);
                        _dtDiagPhase = "等待下一题";
                        _dtDiagLast = "第" + _dtDiagQuestion + "题后等待3秒，已请求下一题";
                        logLine("[日常任务] 煮酒答题：等待3秒后请求下一题，已完成 "
                            + int(bf["questionIndex"]) + "/15");
                    }
                    catch (nextError:Error)
                    {
                        logLine("[日常任务] 煮酒答题：请求下一题失败 " + nextError.message);
                    }
                }
                if (status == 1)
                {
                    var qid:int = int(bf["questionId"]);
                    if (qid > 0 && qid != int(_dtData.quizQuestionId))
                    {
                        // 上一题确认后，按答题器规则留满 3 秒再切到下一题。
                        if (int(_dtData.quizCorrectAt) > 0 && now - int(_dtData.quizCorrectAt) < 3000) return;
                        if (_dtData.quizLearnRecord && !_dtData.quizLearned)
                        {
                            dtLearnBonfireAnswer(bf);
                            _dtDiagPhase = "等待正确答案写入本地库";
                            return;
                        }
                        _dtDiagQuestion = int(bf["questionIndex"]);
                        _dtDiagPhase = "本地题库检索";
                        _dtDiagLast = "收到第" + _dtDiagQuestion + "/15题 id=" + qid;
                        var q:* = bf["getQuestionDataById"](qid);
                        if (!q)
                        {
                            _dtDiagPhase = "题目数据缺失";
                            _dtDiagLast = "本地题目资源缺失 id=" + qid;
                            logLine("[日常任务] 煮酒答题：本地题目资源缺失 id=" + qid + "，跳过此题");
                            _dtData.quizQuestionId = qid;
                            _dtData.quizSent = false;
                            _dtData.quizAgentReply = {ok:false, error:"游戏题目资源缺失"};
                        }
                        else
                        {
                            var choices:Array = [];
                            for (var ci:int = 1; ci <= 4; ci++) choices.push(String(q["Choose" + ci] || ""));
                            _dtData.quizQuestionId = qid;
                            _dtData.quizQuestion = String(q["Question"] || "");
                            _dtData.quizChoices = choices;
                            _dtData.quizRequestId = "quiz-" + qid + "-" + int(bf["questionIndex"]) + "-" + now;
                            _dtQuizLearning.reset("quiz-learn-" + _dtData.quizRequestId);
                            _dtData.quizRequestedAt = now;
                            _dtSince = now;
                            _dtData.quizCorrectAt = 0;
                            _dtData.quizAgentReply = null;
                            _dtData.quizSent = false;
                            _dtData.quizLearned = false;
                            _dtData.quizLearnRecord = null;
                            _dtData.quizLearnRequestId = "";
                            _dtData.quizLearnSentAt = 0;
                            _dtData.quizNextRequestedId = 0;
                            _dtSince = now;
                            try { bf["answerIndex"] = 0; } catch (resetAnswer:Error) { }
                            dtRequestMainAgent("quiz", String(_dtData.quizRequestId), {
                                action:"resolve", questionId:qid,
                                question:String(_dtData.quizQuestion), choices:choices
                            });
                            _dtDiagPhase = "等待本地/AI答案";
                            _dtDiagLast = "第" + _dtDiagQuestion + "题已发送主控板查询";
                            logLine("[日常任务] 煮酒答题：正在查询本地题库/主控板 AI，题目=" + qid);
                        }
                    }

                    var agentReply:Object = _dtData.quizAgentReply as Object;
                    if (qid == int(_dtData.quizQuestionId) && !_dtData.quizSent && agentReply)
                    {
                        var selected:int = int(agentReply["answerIndex"]);
                        // 主控板结果可能晚于本地兜底时限到达（客户端等待预算 24s >
                        // 本地超时兜底）。这种"迟到的答案"必须丢弃：题目已经提交，
                        // 再拿它判题会写错学习记录，也会把问答错位到下一题。
                        var lateReply:Boolean = int(_dtData.quizSubmittedId) == qid
                            && Boolean(agentReply["ok"]);
                        if (lateReply)
                        {
                            _dtData.quizAgentReply = null;
                            dtTrace("late-answer-discarded id=" + qid
                                + " source=" + String(agentReply["source"] || "-"));
                            logLine("[日常任务] 煮酒答题：第" + _dtDiagQuestion
                                + "题已兜底提交，丢弃迟到的答案（来源="
                                + String(agentReply["source"] || "-") + "）");
                        }
                        else if (Boolean(agentReply["ok"]) && selected >= 1 && selected <= 4)
                        {
                            dtSubmitQuizAnswer(selected, qid, bf, now,
                                String(agentReply["source"] || "AI"));
                        }
                        // lateReply 分支已经丢弃过一次，这里不要再把它当成"失败答案"去随机兜底。
                        else if (!lateReply && !Boolean(agentReply["pending"]))
                        {
                            // 兜底：主控板没给可用答案时随机选一个，不中断 15 题流程。
                            var fallback:int = dtRandomQuizAnswer();
                            _dtDiagPhase = "答案请求失败，随机兜底";
                            _dtDiagLast = String(agentReply["error"] || "未得到可用答案")
                                + "；随机选项=" + fallback;
                            logLine("[日常任务] 煮酒答题：主控板未能给出答案（"
                                + String(agentReply["error"] || "未知原因") + "），随机兜底选择" + fallback);
                            dtSubmitQuizAnswer(fallback, qid, bf, now, "random-fallback");
                        }
                    }
                    // 游戏每题只给约30秒，兜底必须早于该时限，否则来不及作答。
                    // 2026-11-30：原来 8s 就随机兜底，而模型实测 P90 可达 20s+，
                    // 导致大量本来能拿到正确答案的题被随机化。现改为 20s：
                    // 客户端等待预算 24s、模型单次尝试 6s×3 次重试（最坏 19.3s），正常路径都会先返回；
                    // 只有真的拿不到时才随机兜底，保证 15 题流程不中断。
                    if (!_dtData.quizSent && qid > 0 && now - int(_dtData.quizRequestedAt) > 20000)
                    {
                        var randomPick:int = dtRandomQuizAnswer();
                        _dtDiagPhase = "答案查询超时，随机兜底";
                        _dtDiagLast = "第" + _dtDiagQuestion + "题未收到本地/AI答案，随机选项=" + randomPick;
                        logLine("[日常任务] 煮酒答题：等待主控板答案超时，随机兜底选择" + randomPick);
                        dtSubmitQuizAnswer(randomPick, qid, bf, now, "random-timeout");
                    }
                    if (_dtData.quizSent && now - int(_dtData.quizSentAt) > 30000
                        && int(bf["answerIndex"]) <= 0 && int(bf["questionId"]) == int(_dtData.quizQuestionId))
                    {
                        _dtDiagPhase = "服务端判题超时";
                        _dtDiagLast = "第" + _dtDiagQuestion + "题等待正确答案回包超时";
                        logLine("[日常任务] 煮酒答题：服务端判题超时，跳过后续题目");
                        dtNext();
                        return;
                    }
                }
                // 不再以“日常成就已达成”提前退出；必须等 answerStatus=3 的 15 题完成信号。
                if (now - _dtSince > 90000)
                { logLine("[日常任务] 煮酒答题：当前题超时，未完成15题，继续后续功能"); dtNext(); }
            }
        }

        // ===== 4. 研习心法 1 次 =====
        // 协议 9032 MentalMethodSend.sendLearnMentalMehtod(channel, 1)
        private function dtMental(now:int):void
        {
            if (dtTaskDone(["研习心法", "心法"])) { logLine("[日常任务] 心法：已达成，跳过"); dtNext(); return; }
            if (_dtSub == 0)
            {
                var channel:int = 1;
                try
                {
                    var mc:* = dtSafeInstance("newFunc.mentalMethod.MentalMethodControl");
                    if (mc && int(mc["selectSlot"]) > 0) channel = int(mc["selectSlot"]);
                }
                catch (e:Error) { }
                try
                {
                    var send:* = def("newFunc.mentalMethod.MentalMethodSend");
                    if (send && "sendLearnMentalMehtod" in send)
                    {
                        send["sendLearnMentalMehtod"](channel, 1);
                        _dtSub = 2; _dtSince = now;
                        logLine("[日常任务] 心法：已发送 channel=" + channel + " 次=1");
                    }
                    else { logLine("[日常任务] 心法：接口不可用，跳过"); dtNext(); }
                }
                catch (e:Error) { logLine("[日常任务] 心法异常: " + e.toString()); dtNext(); }
            }
            else if (_dtSub == 2)
            {
                if (dtTaskDone(["研习心法", "心法"]) || now - _dtSince > 8000) dtNext();
            }
        }

        // ===== 5. 通关【卧龙塔】5 层（GP扫荡） =====
        // 协议 5531 NewTowerSend.requestClearGp([1]) —— 第1重楼=1-10层，含第5层。
        // 前置：GP(vipStatus 1/3)；funcData.historyMax>=10（已通关前10层）。
        private function dtWolong(now:int):void
        {
            if (dtTaskDone(["卧龙塔"])) { logLine("[日常任务] 卧龙塔：已达成，跳过"); dtNext(); return; }
            if (_dtSub == 0)
            {
                var gd:* = def("data.GameData");
                var vip:int = gd ? int(gd["me"]["vipStatus"]) : 0;
                if (vip != 1 && vip != 3)
                { logLine("[日常任务] 卧龙塔：非GP(vip=" + vip + ")，无法扫荡，跳过"); dtNext(); return; }
                var tw:* = dtSafeInstance("ui.newTower.NewTowerControl");
                var hist:int = 0;
                try { hist = int(tw["funcData"]["historyMax"]); } catch (e:Error) { }
                if (hist < 10)
                { logLine("[日常任务] 卧龙塔：未通关前10层(historyMax=" + hist + ")，跳过"); dtNext(); return; }
                try
                {
                    var send:* = def("ui.newTower.protocal.NewTowerSend");
                    if (send && "requestClearGp" in send)
                    {
                        send["requestClearGp"]([1]);
                        _dtSub = 2; _dtSince = now;
                        logLine("[日常任务] 卧龙塔：GP扫荡已发送 [1]（第1重楼 1-10层）");
                    }
                    else { logLine("[日常任务] 卧龙塔：接口不可用，跳过"); dtNext(); }
                }
                catch (e:Error) { logLine("[日常任务] 卧龙塔异常: " + e.toString()); dtNext(); }
            }
            else if (_dtSub == 2)
            {
                if (dtTaskDone(["卧龙塔"]) || now - _dtSince > 8000) dtNext();
            }
        }

        // 调试日志：POST 到本地 hook-log（swf-proxy 追加写 src/hook/dist/hook-log.txt）。
        private function dtPostLog(msg:String):void
        {
            try
            {
                var req:URLRequest = new URLRequest("/www_sjsj/myt/hook-log");
                req.method = URLRequestMethod.POST;
                req.contentType = "text/plain; charset=utf-8";
                req.data = "[日常任务调试] " + msg + "\n";
                var loader:URLLoader = new URLLoader();
                loader.load(req);
            }
            catch (e:Error) { }
        }

        // 枚举过关斩将 Send/Control 类公开方法，定位"扫荡"接口（主代码 SWF 加密无法静态读取）。
        private function dtDumpConquerClasses():void
        {
            if (_dtConquerDumped) return;
            _dtConquerDumped = true;
            try
            {
                var names:Array = [
                    "net.protocol.conquer.Send",
                    "control.conquer.ConquerControl"
                ];
                for each (var nm:String in names)
                {
                    var cls:* = def(nm);
                    if (!cls) { dtPostLog("类不可用: " + nm); continue; }
                    var x:XML = describeType(cls);
                    var methods:Array = [];
                    var vars:Array = [];
                    var accs:Array = [];
                    var m:XML;
                    for each (m in x..method) methods.push(String(m.@name));
                    for each (m in x..variable) vars.push(String(m.@name));
                    for each (m in x..accessor) accs.push(String(m.@name));
                    dtPostLog("=== " + nm + " ===");
                    dtPostLog(" 方法: " + methods.join(","));
                    dtPostLog(" 变量: " + vars.join(","));
                    dtPostLog(" 存取器: " + accs.join(","));
                }
            }
            catch (e:Error) { dtPostLog("枚举异常: " + e.toString()); }
        }

        // ===== 6. 通关过关斩将（简单+精英，各刷到每日次数用尽） =====
        // 简单=type1/pass900001，精英=type2/pass910001，各每天 3 次完整通关（每次=5层选魂战斗）。
        // 正确流程（2026-11-08 修复，旧版全程 dispatch[1] 是根因）：
        //   层1: dispatch CONQUER_START_GAME[1] → sendEnterConquer(5427) → 进本打第1层领主
        //   层2-5: 击杀后弹选魂面板 → sendSelectSoul(位置1, 层数)(5423) → 回包5424 → conquerLevel++ → 进本打第N层
        //   层5击杀 → ConquerData.complete=true → 评价面板(EvaluateControl) → 抽牌(RewardControl) → sendExitConquer
        // 旧版 bug：全程 dispatch[1]（每次都 sendEnterConquer）。服务器端首次运行允许自动推进（打完一轮），
        //   但二次运行开始必须走 sendSelectSoul 选魂，导致"打第一个怪物后不会打第二个"（卡在层1→层2）。
        // 自动抽牌：5434奖励已到(rewardGot) → 关评价(EVALUATE_PANEL_CLOSE+closePanel) → RewardControl.isPopUp
        //   → onClientRequestReward(自动翻牌) → onClickConfirm(确认) → sendGetReward+sendExitConquer。
        //
        // 2026-11-15 用户要求：过关斩将改为"扫荡"，不需要攻击，扫荡一次即可。
        // 游戏主代码 SWF 加密无法静态读取，需运行时枚举 Send/Control 类方法定位扫荡接口。
        // 故 dtConquer 开头调用 dtDumpConquerClasses()（POST /www_sjsj/myt/hook-log），
        // 待用户运行 F3 后从 src/hook/dist/hook-log.txt 拿到方法清单再实现扫荡。
        private function dtConquer(now:int):void
        {
            dtDumpConquerClasses();
            if (dtTaskDone(["过关斩将"])) { logLine("[日常任务] 过关斩将：已达成，跳过"); dtNext(); return; }
            var cc:* = dtSafeInstance("control.conquer.ConquerControl");
            if (!cc) { logLine("[日常任务] 过关斩将：模块不可用，跳过"); dtNext(); return; }
            var modes:Array = [
                {type:1, pass:900001, name:"简单"},
                {type:2, pass:910001, name:"精英"}
            ];
            if (_dtData.modeIdx == null) _dtData.modeIdx = 0;
            if (_dtSub == 0)
            {
                // 选择当前档：剩余次数>0 则开面板；否则切下一档。
                while (int(_dtData.modeIdx) < modes.length)
                {
                    var m:* = modes[int(_dtData.modeIdx)];
                    var rem:int = dtPassRemaining(int(m.pass));
                    if (rem > 0 || rem == -1)
                    {
                        _dtData.passId = int(m.pass);
                        _dtData.modeType = int(m.type);
                        _dtData.modeName = String(m.name);
                        _dtData.runs = 0;
                        _dtData.maxRuns = rem > 0 ? rem : 3;
                        _dtData.started = false; _dtData.level = 1;
                        _dtData.rewardGot = false; _dtData.cardsFlipped = false;
                        _dtData.cardsConfirmed = false; _dtData.sub4Step = 0;
                        _dtData.retry = 0; _dtData.enterTries = 0; _dtData.kills = 0;
                        _dtData.killOne = false; _dtData.killOneAt = 0;
                        try
                        {
                            cc["openPanel"](false, true, int(m.type));
                            logLine("[日常任务] 过关斩将" + m.name + "：开面板，剩余次数=" + rem + "（每次通关需5层选魂）");
                        }
                        catch (e0:Error)
                        {
                            try { cc["openPanel"](); }
                            catch (e1:Error) { logLine("[日常任务] 过关斩将openPanel异常: " + e1.toString()); _dtData.modeIdx = int(_dtData.modeIdx) + 1; _dtSince = now; return; }
                        }
                        _dtSub = 1; _dtSince = now;
                        return;
                    }
                    logLine("[日常任务] 过关斩将" + m.name + "：今日次数已用尽(" + rem + ")，切下一档");
                    _dtData.modeIdx = int(_dtData.modeIdx) + 1;
                }
                logLine("[日常任务] 过关斩将：简单/精英今日次数均已用完，完成");
                dtNext();
            }
            else if (_dtSub == 1)
            {
                // 触发进本/选魂
                if (!dtConquerPanelReady())
                {
                    // openPanel 未就绪时不注册 CONQUER_START_GAME 监听器，dispatch 会丢失
                    if (now - _dtSince > 15000)
                    { logLine("[日常任务] 过关斩将" + _dtData.modeName + "：面板资源加载超时，跳过该档"); _dtData.modeIdx = int(_dtData.modeIdx) + 1; _dtSub = 0; _dtSince = now; }
                    return;
                }
                if (dtConquerComplete(cc))
                { logLine("[日常任务] 过关斩将" + _dtData.modeName + "：5层全部完成，进入结算"); _dtSub = 4; _dtSince = now; return; }
                var clv:int = dtConquerLevel(cc);
                _dtData.level = clv;
                if (!_dtData.started)
                {
                    // 第1层：必须 sendEnterConquer（5427）
                    _dtData.started = true;
                    dtDispatchConquerStart(1);
                    logLine("[日常任务] 过关斩将" + _dtData.modeName + "：触发进本（层1 sendEnterConquer）");
                }
                else
                {
                    // 第2-5层：选魂 sendSelectSoul（位置1；层数参数服务器忽略，回包5424推进conquerLevel）
                    if (clv < 5)
                    {
                        try { def("net.protocol.conquer.Send")["sendSelectSoul"](1, clv + 1); }
                        catch (e:Error) { logLine("[日常任务] 过关斩将sendSelectSoul异常: " + e.toString()); }
                        logLine("[日常任务] 过关斩将" + _dtData.modeName + "：选魂进层" + (clv + 1) + "（sendSelectSoul pos=1）");
                    }
                    else
                    {
                        // clv>=5 但未 complete：等待服务器推送
                        if (now - _dtSince > 10000)
                        { logLine("[日常任务] 过关斩将" + _dtData.modeName + "：层数异常(clv=" + clv + " 未complete)，跳过该档"); _dtData.modeIdx = int(_dtData.modeIdx) + 1; _dtSub = 0; _dtSince = now; }
                        return;
                    }
                }
                _dtSub = 2; _dtSince = now;
            }
            else if (_dtSub == 2)
            {
                // 等进本
                if (dtInArea(4))
                {
                    _dtPassId = int(_dtData.passId);
                    _dtSub = 3; _dtSince = now; _dtData.retry = 0;
                    logLine("[日常任务] 过关斩将" + _dtData.modeName + "：已进本(area=4) 层" + dtConquerLevel(cc) + "，开始战斗");
                    return;
                }
                if (now - _dtSince > 30000)
                {
                    var clv2:int = dtConquerLevel(cc);
                    if (clv2 > 1 || int(_dtData.level) > 1)
                    {
                        // 已推进到层2+（5424已到），只是303换房延迟 → 继续等
                        if (clv2 != int(_dtData.level)) _dtData.level = clv2;
                        _dtSince = now;
                        logLine("[日常任务] 过关斩将" + _dtData.modeName + "：选魂已确认(层" + clv2 + ")，等待进本(303)");
                    }
                    else
                    {
                        // 层1未进本成功：重试 dispatch[1]
                        _dtData.retry = int(_dtData.retry) + 1;
                        _dtSub = 1; _dtSince = now;
                        logLine("[日常任务] 过关斩将" + _dtData.modeName + "：进本超时，重试第" + _dtData.retry + "次(层1)");
                        if (int(_dtData.retry) >= 6)
                        { logLine("[日常任务] 过关斩将" + _dtData.modeName + "：多次进本失败，跳过该档"); _dtData.modeIdx = int(_dtData.modeIdx) + 1; _dtSub = 0; _dtSince = now; _dtData.retry = 0; }
                    }
                }
            }
            else if (_dtSub == 3)
            {
                // 战斗
                if (dtConquerComplete(cc))
                { logLine("[日常任务] 过关斩将" + _dtData.modeName + "：5层全部完成，进入结算"); _dtSub = 4; _dtSince = now; return; }
                if (!dtInArea(4))
                {
                    _dtData.kills = int(_dtData.kills) + 1;
                    _dtSub = 5; _dtSince = now;
                    logLine("[日常任务] 过关斩将" + _dtData.modeName + "：第" + _dtData.kills + "层领主已击杀，回面板选魂");
                    return;
                }
                if (now - _dtSince > 480000)
                { logLine("[日常任务] 过关斩将" + _dtData.modeName + "：单层战斗超时(8分钟)，跳过该档"); _dtData.modeIdx = int(_dtData.modeIdx) + 1; _dtSub = 0; _dtSince = now; return; }
                if (_dtCombat) _dtCombat.attackAndAdvance(now, _dtPassId, -1);
            }
            else if (_dtSub == 5)
            {
                // 回面板：等服务器确认击杀(5430 killOne) + 选魂面板弹出，再回子状态1选魂。
                // 5430 = 服务器端层结算完成信号，此时 sendSelectSoul 才会被立即处理（避免"延迟好长"）。
                if (_dtData.killOne && now - int(_dtData.killOneAt || 0) >= 1000)
                {
                    _dtData.killOne = false;
                    _dtSub = 1; _dtSince = now;
                }
                else if (now - _dtSince > 15000)
                {
                    // 兜底：5430 未收到也继续（超时15秒）
                    _dtData.killOne = false;
                    _dtSub = 1; _dtSince = now;
                    logLine("[日常任务] 过关斩将" + _dtData.modeName + "：击杀确认超时(15秒)，兜底选魂");
                }
            }
            else if (_dtSub == 4)
            {
                // 结算：评价→抽牌→退出
                dtConquerSettle(now, cc);
            }
            else if (_dtSub == 6)
            {
                // 退出判定：只看战斗区域（回主城 currentFightArea=0）。
                // 不用 zcIsInRoom()——主城 isInRoom=true 会让 !zcIsInRoom() 恒为 false，导致永远等待。
                var exited:Boolean = !dtInFightAny();
                if (!exited && now - _dtSince <= 15000) return;   // 等待退出，最多15秒
                _dtData.runs = int(_dtData.runs) + 1;
                var m2:* = modes[int(_dtData.modeIdx)];
                var rem2:int = dtPassRemaining(int(m2.pass));
                logLine("[日常任务] 过关斩将" + m2.name + "：本轮完成，剩余次数=" + rem2 + " 已刷" + _dtData.runs + "/" + _dtData.maxRuns);
                if (dtTaskDone(["过关斩将"]))
                { logLine("[日常任务] 过关斩将：任务已达成，提前结束"); dtNext(); return; }
                if ((rem2 > 0 || rem2 == -1) && int(_dtData.runs) < int(_dtData.maxRuns))
                {
                    _dtSub = 0; _dtSince = now;   // 同档继续刷下一轮
                }
                else
                {
                    _dtData.modeIdx = int(_dtData.modeIdx) + 1;
                    _dtSub = 0; _dtSince = now;
                }
            }
        }

        // 结算：评价面板自动关闭 → 抽牌自动翻牌+确认 → 退出。
        private function dtConquerSettle(now:int, cc:*):void
        {
            var ev:* = dtSafeInstance("ui.evaluate.EvaluateControl");
            var rw:* = dtSafeInstance("ui.newReward.RewardControl");
            var step:int = int(_dtData.sub4Step || 0);
            if (step == 0)
            {
                // 等评价面板 + 奖励已到(5434 rewardGot)，再关评价。
                var evOpen:Boolean = ev && ev["data"] != null;
                if (evOpen && _dtData.rewardGot)
                {
                    try
                    {
                        var le:* = def("event.LocalEvent");
                        if (le) def("cfg.Global")["g_LocalEvents"].dispatchEvent(new le("EVALUATE_PANEL_CLOSE"));
                        ev["closePanel"]();
                    }
                    catch (e:Error) { }
                    _dtData.sub4Step = 1; _dtSince = now;
                    logLine("[日常任务] 过关斩将" + _dtData.modeName + "：评价面板已关闭，等待抽牌");
                    return;
                }
                if (!evOpen && _dtData.rewardGot)
                { _dtData.sub4Step = 1; _dtSince = now; return; }
                if (now - _dtSince > 60000)
                { logLine("[日常任务] 过关斩将" + _dtData.modeName + "：结算超时(评价)，强制退出"); dtConquerForceExit(); _dtSub = 6; _dtSince = now; }
            }
            else if (step == 1)
            {
                var popup:Boolean = rw && rw["isPopUp"]();
                if (popup)
                {
                    if (!_dtData.cardsFlipped)
                    {
                        var rwLen:int = 0;
                        try { rwLen = int(cc["m_rewardVec"].length); } catch (e:Error) { }
                        try { cc["onClientRequestReward"](null); }
                        catch (e:Error) { logLine("[日常任务] 过关斩将翻牌异常: " + e.toString()); }
                        _dtData.cardsFlipped = true; _dtData.flipSince = now;
                        logLine("[日常任务] 过关斩将" + _dtData.modeName + "：抽牌面板出现，自动翻牌（奖励数=" + rwLen + "）");
                    }
                    else if (!_dtData.cardsConfirmed && now - int(_dtData.flipSince || 0) > 800)
                    {
                        try { cc["onClickConfirm"](null); }
                        catch (e:Error) { logLine("[日常任务] 过关斩将确认异常: " + e.toString()); }
                        _dtData.cardsConfirmed = true; _dtData.confirmSince = now;
                        logLine("[日常任务] 过关斩将" + _dtData.modeName + "：抽牌已确认，等待退出");
                        _dtSub = 6; _dtSince = now;
                    }
                    return;
                }
                // 无抽牌面板：可能5436自动退出 或 无奖励直接退出（只看战斗区域，不用 zcIsInRoom）。
                if (!dtInFightAny()) { _dtSub = 6; _dtSince = now; }
                else if (now - _dtSince > 15000) { logLine("[日常任务] 过关斩将" + _dtData.modeName + "：抽牌未出现，强制退出"); dtConquerForceExit(); _dtSub = 6; _dtSince = now; }
            }
        }

        private function dtConquerForceExit():void
        {
            try { def("net.protocol.conquer.Send")["sendExitConquer"](); }
            catch (e:Error) { }
        }

        // 派发 CONQUER_START_GAME（动态构造 LocalEvent，Hook.as 无 import）。
        private function dtDispatchConquerStart(v:int):void
        {
            try
            {
                var le:* = def("event.LocalEvent");
                if (le) def("cfg.Global")["g_LocalEvents"].dispatchEvent(new le("CONQUER_START_GAME", [v]));
            }
            catch (e:Error) { }
        }

        private function dtConquerLevel(cc:*):int
        {
            try
            {
                var d:* = cc["m_data"];
                if (d && "conquerLevel" in d) return int(d["conquerLevel"]);
            }
            catch (e:Error) { }
            return 1;
        }

        private function dtConquerPanelReady():Boolean
        {
            var result:Boolean = true;
            try
            {
                var rc:* = dtSafeInstance("control.conquer.ConquerResourceControl");
                if (rc && !rc["complete"]) result = false;
            }
            catch (e:Error) { result = false; }
            return result;
        }

        private function dtConquerComplete(cc:*):Boolean
        {
            try
            {
                var d:* = cc["m_data"];
                if (d && "complete" in d) return Boolean(d["complete"]);
            }
            catch (e:Error) { }
            return false;
        }

        // 5434（过关斩将奖励回包）：记录奖励已到，供结算阶段关评价后自动翻牌。
        private function dtHookReward():void
        {
            if (_dtHookRewardInfo) return;
            try
            {
                var nd:* = def("signal.NetData");
                var dic:* = nd ? nd["g_msgDic"] : null;
                var orig:* = dic ? dic[5434] : null;
                if (orig is Function)
                {
                    var self:Hook = this;
                    dic[5434] = function(b:*):void
                    {
                        if (self._dtOn) self._dtData.rewardGot = true;
                        orig(b);
                    };
                    _dtHookRewardInfo = {original: orig, wrapper: dic[5434]};
                }
            }
            catch (e:Error) { }
        }

        private function dtUnhookReward():void
        {
            if (!_dtHookRewardInfo) return;
            try
            {
                var nd:* = def("signal.NetData");
                var dic:* = nd ? nd["g_msgDic"] : null;
                if (dic && dic[5434] === _dtHookRewardInfo.wrapper) dic[5434] = _dtHookRewardInfo.original;
            }
            catch (e:Error) { }
            _dtHookRewardInfo = null;
        }

        // 5430（过关斩将击杀确认）：服务器端层结算完成，选魂面板弹出。记录时间供 sendSelectSoul 时机。
        private function dtHookKillOne():void
        {
            if (_dtHookKillOneInfo) return;
            try
            {
                var nd:* = def("signal.NetData");
                var dic:* = nd ? nd["g_msgDic"] : null;
                var orig:* = dic ? dic[5430] : null;
                if (orig is Function)
                {
                    var self:Hook = this;
                    dic[5430] = function(b:*):void
                    {
                        if (self._dtOn) { self._dtData.killOne = true; self._dtData.killOneAt = getTimer(); }
                        orig(b);
                    };
                    _dtHookKillOneInfo = {original: orig, wrapper: dic[5430]};
                }
            }
            catch (e:Error) { }
        }

        private function dtUnhookKillOne():void
        {
            if (!_dtHookKillOneInfo) return;
            try
            {
                var nd:* = def("signal.NetData");
                var dic:* = nd ? nd["g_msgDic"] : null;
                if (dic && dic[5430] === _dtHookKillOneInfo.wrapper) dic[5430] = _dtHookKillOneInfo.original;
            }
            catch (e:Error) { }
            _dtHookKillOneInfo = null;
        }

        // 某 pass 的今日剩余次数 = cycleCount - getPassComCount；无法读取返回 -1（视为可刷，上限兜底3）。
        private function dtPassRemaining(passId:int):int
        {
            var result:int = -1;
            try
            {
                var gd:* = def("data.GameData");
                var cl:* = gd ? gd["g_comPassList"] : null;
                var used:int = cl ? int(cl["getPassComCount"](passId)) : 0;
                var kb:* = gd ? gd["g_passKeyBox"] : null;
                var pd:* = kb ? kb["getValue"](passId) : null;
                var limit:int = pd ? int(pd["cycleCount"]) : 3;
                result = limit - used;
            }
            catch (e:Error) { }
            return result;
        }

        // ===== 7. 躲猫猫（接任务→读答案→猎魂/收集→领奖） =====
        // 纯协议: 8204 接受 / 8206 收集(type=2) / 8201 领奖。
        // type=1(战斗): openHunterSoulRoom(info) 开对应魂房间 → requestEnterPass 进猎魂本
        //   → FarmFight 击杀 → 服务器 8207 state=3 → 领奖。
        // type=2(找物): sendCollectItem(8206) 即完成。
        // type=3-6(卧龙塔/过关斩将/冒险/故事): 谜题答案在对应玩法，等服务器判定(8207)。
        // 2026-11-09 修复: 旧版 jumpToHunterSoul 只开猎魂殿大厅面板不会自动进本 → 永远超时跳过。
        private function dtCatchCat(now:int):void
        {
            var cc:* = dtSafeInstance("control.catchCat.CatchCatModule");
            if (!cc) { logLine("[日常任务] 躲猫猫：模块不可用，跳过"); dtNext(); return; }
            dtLearnCatchCat();
            if (dtTaskDone(["躲猫猫"]))
            {
                if (dtHideLearnPending(now)) return;
                logLine("[日常任务] 躲猫猫：已达成，跳过");
                dtNext();
                return;
            }
            if (_dtSub == 0)
            {
                var today:* = dtTodayCatchData(cc);
                if (!today)
                { logLine("[日常任务] 躲猫猫：未找到今日谜题，跳过"); dtNext(); return; }
                _dtData.hideId = int(today["id"]);
                _dtData.type = int(today["type"]);
                _dtData.info = int(today["info"]);
                _dtData.state = int(today["state"]);
                _dtData.today = today;
                logLine("[日常任务] 躲猫猫：今日 HideId=" + _dtData.hideId + " type=" + _dtData.type
                    + " ItemId=" + _dtData.info + " state=" + _dtData.state
                    + " Tips=" + String(today["describe"] || ""));
                _dtData.hideRequestId = "hide-" + _dtData.hideId + "-" + now;
                _dtData.hideAgentReply = null;
                _dtData.hideLearned = false;
                dtRequestMainAgent("hide", String(_dtData.hideRequestId), {
                    action: "resolve",
                    hideId: int(_dtData.hideId),
                    type: int(_dtData.type),
                    info: int(_dtData.info),
                    clue: String(today["describe"] || "")
                });
                logLine("[日常任务] 躲猫猫：优先查询本地提示词/答案库，未命中时由主控板 AI 分析");
                _dtSub = 1; _dtSince = now;
            }
            else if (_dtSub == 1)
            {
                var hideReply:Object = _dtData.hideAgentReply as Object;
                if (hideReply && !_dtData.hideReplyLogged)
                {
                    _dtData.hideReplyLogged = true;
                    if (Boolean(hideReply["ok"]))
                    {
                        _dtData.hideSuggestion = String(hideReply["answerText"] || "");
                        if (String(hideReply["source"] || "") == "local"
                            && int(_dtData.info) <= 0
                            && int(hideReply["type"]) == int(_dtData.type)
                            && int(hideReply["info"]) > 0)
                        {
                            _dtData.info = int(hideReply["info"]);
                            logLine("[日常任务] 躲猫猫：本地向量库补全了服务器未给出的目标 ID=" + _dtData.info);
                        }
                        logLine("[日常任务] 躲猫猫：" + String(hideReply["source"] || "AI")
                            + "分析提示，建议答案=" + (_dtData.hideSuggestion || "（空）"));
                    }
                    else logLine("[日常任务] 躲猫猫：主控板暂未能解析提示（"
                        + String(hideReply["error"] || "未知原因") + "），继续按服务器任务数据执行");
                }
                // state: 1=可接 2=进行中 3=可领 4=已领 0/5=非今日/过期
                _dtData.state = int(_dtData.today["state"]);
                var st:int = int(_dtData.state);
                if (st == 4)
                {
                    dtLearnCatchCat();
                    if (dtHideLearnPending(now)) return;
                    logLine("[日常任务] 躲猫猫：已领取，完成");
                    dtNext();
                    return;
                }
                if (st == 1)
                {
                    try { def("net.protocol.catchCat.Send")["sendAcceptHide"](int(_dtData.hideId)); }
                    catch (e:Error) { }
                    logLine("[日常任务] 躲猫猫：已发送接受(8204)");
                    if (now - _dtSince > 8000) { logLine("[日常任务] 躲猫猫：接受后状态未推进，跳过"); dtNext(); }
                    return;
                }
                if (st == 3)
                {
                    dtLearnCatchCat(); // state=3 是服务端确认已解题/完成
                    // 直接领奖
                    try { def("net.protocol.catchCat.Send")["sendGetDailyReward"](int(_dtData.hideId)); }
                    catch (e:Error) { }
                    logLine("[日常任务] 躲猫猫：已发送领奖(8201)");
                    _dtSub = 4; _dtSince = now;
                    return;
                }
                if (st == 2 || st == 6)
                {
                    if (int(_dtData.type) == 2)
                    {
                        // 找物品类：纯协议收集即完成（state 2/6 都可收集，见 CatchCatModule.onClickItem）。
                        try { def("net.protocol.catchCat.Send")["sendCollectItem"](int(_dtData.hideId)); }
                        catch (e:Error) { }
                        logLine("[日常任务] 躲猫猫：已发送收集(8206) type=2");
                        _dtSub = 3; _dtSince = now;
                    }
                    else if (int(_dtData.type) == 1)
                    {
                        // 战斗类（猎魂）：进猎魂本击杀目标魂 → 服务器 8207 state=3 → 领奖。
                        logLine("[日常任务] 躲猫猫：开始猎魂战斗 目标魂=" + _dtData.info);
                        _dtData.huntRoom = false; _dtData.huntEnter = false;
                        _dtData.jumpTries = 0;
                        _dtSub = 2; _dtSince = now;
                    }
                    else
                    {
                        // type 3-6（卧龙塔/过关斩将/冒险/故事）：谜题答案藏在对应玩法。
                        // F3 序列5/6 已做过卧龙塔/过关斩将（可能已触发服务器判定→8207 state=3）；
                        // 这里等服务器判定，未推进则超时跳过（不误当猎魂去开错本）。
                        if (!_dtData.typeWait) { _dtData.typeWait = true; _dtSince = now; }
                        logLine("[日常任务] 躲猫猫：type=" + _dtData.type + " 需在对应玩法找答案，等服务器判定(state=" + st + ")");
                        if (now - _dtSince > 300000)
                        { logLine("[日常任务] 躲猫猫：type=" + _dtData.type + " 等待判定超时(5分钟)，跳过"); dtNext(); }
                    }
                    return;
                }
                logLine("[日常任务] 躲猫猫：状态异常(" + st + ")，跳过");
                dtNext();
            }
            else if (_dtSub == 2)
            {
                _dtData.state = int(_dtData.today["state"]);
                if (int(_dtData.state) == 3)
                { logLine("[日常任务] 躲猫猫：猎魂完成"); dtExitHunt(); _dtSub = 3; _dtSince = now; return; }
                if (dtInArea(3))
                {
                    // 猎魂副本 passID（hunterData.passID）——不能用魂ID(info)当 passId，
                    // 否则 visiblePortal/g_passKeyBox 查不到副本配置。
                    if (!_dtData.passId)
                    {
                        var hd:* = dtSafeInstance("data.hunterSoul.HunterDataModel");
                        var hdata:* = hd ? hd["getHunterDataBySoulId"](int(_dtData.info)) : null;
                        _dtData.passId = hdata ? int(hdata["passID"]) : 0;
                    }
                    _dtPassId = int(_dtData.passId);
                    if (_dtCombat) _dtCombat.attackAndAdvance(now, _dtPassId, -1);
                    if (now - _dtSince > 480000)
                    { logLine("[日常任务] 躲猫猫：猎魂战斗超时(8分钟)，跳过"); dtExitHunt(); dtNext(); }
                    return;
                }
                // 未进猎魂本：真正进本（openHunterSoulRoom 开对应魂房间 → requestEnterPass 进本）。
                // 旧版 jumpToHunterSoul 只打开猎魂殿大厅面板，不会自动进本 → 永远卡"未进本"超时跳过。
                var rc:* = dtSafeInstance("control.room.RoomControl");
                if (!_dtData.huntRoom)
                {
                    _dtData.huntRoom = true; _dtData.huntSince = now;
                    try
                    {
                        // 先校验目标魂 ID 有效（info=魂ID，openHunterSoulRoom 内部 getHunterDataBySoulId 会 NPE）。
                        var hdck:* = dtSafeInstance("data.hunterSoul.HunterDataModel");
                        var hdck2:* = hdck ? hdck["getHunterDataBySoulId"](int(_dtData.info)) : null;
                        if (!hdck2)
                        { logLine("[日常任务] 躲猫猫：目标魂ID无效 " + _dtData.info + "，跳过"); dtNext(); return; }
                        if (rc && "openHunterSoulRoom" in rc)
                        {
                            rc["openHunterSoulRoom"](int(_dtData.info));
                            logLine("[日常任务] 躲猫猫：已开猎魂房间 魂=" + _dtData.info + "（等待建房→requestEnterPass）");
                        }
                        else
                        { logLine("[日常任务] 躲猫猫：RoomControl.openHunterSoulRoom 不可用，跳过"); dtNext(); return; }
                    }
                    catch (e:Error)
                    { logLine("[日常任务] 躲猫猫：openHunterSoulRoom异常 " + e.toString()); }
                }
                else if (!_dtData.huntEnter && now - int(_dtData.huntSince || 0) >= 2000)
                {
                    _dtData.huntEnter = true;
                    try
                    {
                        var roomType:int = 0;
                        var stt:* = rc ? rc["stateData"] : null;
                        if (stt && "roomType" in stt) roomType = int(stt["roomType"]);
                        if (roomType != 0 && rc && "requestEnterPass" in rc)
                        {
                            rc["requestEnterPass"](roomType);
                            logLine("[日常任务] 躲猫猫：requestEnterPass(" + roomType + ") 进猎魂本");
                        }
                        else
                        {
                            _dtData.huntEnter = false;
                            logLine("[日常任务] 躲猫猫：猎魂房间未就绪(roomType=" + roomType + ")，等待");
                        }
                    }
                    catch (e:Error)
                    { logLine("[日常任务] 躲猫猫：requestEnterPass异常 " + e.toString()); _dtData.huntEnter = false; }
                }
                // 进本失败重试：重新开房间，最多5次。
                if (now - int(_dtData.huntSince || 0) > 15000 && int(_dtData.jumpTries) < 5)
                {
                    _dtData.jumpTries = int(_dtData.jumpTries) + 1;
                    _dtData.huntRoom = false; _dtData.huntSince = now;
                    logLine("[日常任务] 躲猫猫：猎魂进本重试 第" + _dtData.jumpTries + "次");
                }
                if (now - _dtSince > 60000)
                { logLine("[日常任务] 躲猫猫：未能进入猎魂本(60秒)，跳过"); dtNext(); }
            }
            else if (_dtSub == 3)
            {
                _dtData.state = int(_dtData.today["state"]);
                if (int(_dtData.state) == 3)
                {
                    dtLearnCatchCat();
                    try { def("net.protocol.catchCat.Send")["sendGetDailyReward"](int(_dtData.hideId)); }
                    catch (e:Error) { }
                    logLine("[日常任务] 躲猫猫：已发送领奖(8201)");
                    _dtSub = 4; _dtSince = now;
                }
                else if (now - _dtSince > 8000)
                { logLine("[日常任务] 躲猫猫：收集后状态未推进，跳过"); dtNext(); }
            }
            else if (_dtSub == 4)
            {
                if (int(_dtData.today["state"]) == 4 || now - _dtSince > 5000)
                {
                    dtLearnCatchCat();
                    if (dtHideLearnPending(now)) return;
                    dtNext();
                }
            }
        }

        private function dtLearnCatchCat():void
        {
            if (_dtData.hideLearned || _dtData.hideLearnFailed || int(_dtData.hideId) <= 0) return;
            var clue:String = "";
            try
            {
                if (!_dtData.today || int(_dtData.today["state"]) < 3) return;
                if (_dtStandalone == "catchcat" && int(_dtData.today["state"]) == 4)
                    _dtStandaloneSuccess = true;
                clue = String(_dtData.today["describe"] || "");
            }
            catch (e:Error) { return; }
            if (!clue) return;
            if (!_dtData.hideLearnRecord)
            {
                _dtData.hideLearnRecord = {
                    action: "learn",
                    record: {
                        kind: "hide",
                        clue: clue,
                        type: int(_dtData.type),
                        info: int(_dtData.info),
                        answerText: "type=" + int(_dtData.type) + ";info=" + int(_dtData.info),
                        suggestion: String(_dtData.hideSuggestion || ""),
                        source: "server"
                    }
                };
                _dtData.hideLearnRequestId = "hide-learn-" + int(_dtData.hideId);
                _dtData.hideCompletedAt = getTimer();
                _dtData.hideLearnSentAt = 0;
                _dtData.hideLearnFailed = false;
            }
            if (getTimer() - int(_dtData.hideLearnSentAt || 0) < 2500) return;
            _dtData.hideLearnSentAt = getTimer();
            dtRequestMainAgent("hide", String(_dtData.hideLearnRequestId), _dtData.hideLearnRecord);
            _dtDiagPhase = "躲猫猫答案写入本地向量库中";
        }

        private function dtHideLearnPending(now:int):Boolean
        {
            if (!_dtData.hideLearnRecord || _dtData.hideLearned || _dtData.hideLearnFailed) return false;
            dtLearnCatchCat();
            if (_dtData.hideLearned) return false;
            if (now - int(_dtData.hideCompletedAt) < 10000) return true;
            _dtDiagPhase = "躲猫猫答案写库回执超时";
            _dtDiagLast = "已重试，仍未收到主控板确认";
            logLine("[日常任务] 躲猫猫：写库回执超时，保留已知答案并继续任务");
            _dtData.hideLearnFailed = true;
            return false;
        }

        private function dtTodayCatchData(cc:*):*
        {
            try
            {
                var startId:int = int(cc["startId"]);
                var now:Date = new Date();
                var mmdd:int = (now.getMonth() + 1) * 100 + now.getDate();
                for (var i:int = 0; i < 7; i++)
                {
                    var d:* = cc["getCatchCatDataByIndex"](i);
                    if (d && int(d["date"]) == mmdd) return d;
                }
            }
            catch (e:Error) { }
            return null;
        }

        private function dtExitHunt():void
        {
            try
            {
                var mapSend:* = def("net.protocol.map.Send");
                if (mapSend && "leaveInstance" in mapSend) mapSend["leaveInstance"]();
            }
            catch (e:Error) { }
        }

        // ===== 8. 领取日常等级奖励 =====
        // 协议 4372 Send.getActAward(level, 1)（daily 等级奖励，m_currentTab=1）。
        private function dtClaim(now:int):void
        {
            if (_dtSub == 0)
            {
                try
                {
                    var mm:* = dtSafeInstance("data.medal.MedalModel");
                    var l1:* = mm ? mm["list1"] : null;
                    if (l1 && l1.length)
                    {
                        var sent:int = 0;
                        var dailyPoint:int = int(mm["daily"]);
                        for each (var e:* in l1)
                        {
                            // e = [point, claimed, res, level]. 领取条件是当前日活跃度达到 point，
                            // e[1] 只是服务端的已领取标记（0/1），不能拿它和活跃度阈值比较。
                            if (e && dailyPoint >= int(e[0]) && int(e[1]) != 1)
                            {
                                try
                                {
                                    def("net.protocol.achieve.Send")["getActAward"](int(e[3]), 1);
                                    sent++;
                                }
                                catch (err:Error) { }
                            }
                        }
                        logLine("[日常任务] 领奖：已请求领取日常等级奖励 " + sent + " 项");
                    }
                    else logLine("[日常任务] 领奖：无日常等级奖励数据，跳过");
                }
                catch (e:Error) { logLine("[日常任务] 领奖异常: " + e.toString()); }
                _dtSub = 1; _dtSince = now;
            }
            else if (_dtSub == 1)
            {
                if (now - _dtSince > 3000) dtNext();
            }
        }

        // ===== 辅助 =====
        private function dtInArea(area:int):Boolean
        {
            var cfg:* = def("cfg.staticCFG");
            return cfg && int(cfg["currentFightArea"]) == area;
        }

        private function dtInFightAny():Boolean
        {
            var cfg:* = def("cfg.staticCFG");
            return cfg && int(cfg["currentFightArea"]) != 0;
        }
