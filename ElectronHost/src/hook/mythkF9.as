package
{
    import flash.display.DisplayObject;
    import flash.display.DisplayObjectContainer;
    import flash.display.Stage;
    import flash.events.Event;
    import flash.events.IOErrorEvent;
    import flash.events.SecurityErrorEvent;
    import flash.external.ExternalInterface;
    import flash.net.URLLoader;
    import flash.net.URLRequest;
    import flash.net.URLRequestMethod;
    import flash.text.TextField;
    import flash.utils.clearInterval;
    import flash.utils.getDefinitionByName;
    import flash.utils.getQualifiedClassName;
    import flash.utils.getTimer;
    import flash.utils.setInterval;

    // 校场 1V1 一键循环：进频道 -> 建房 -> 匹配 -> 战斗 -> 下一场。
    public class mythkF9
    {
        private static const NORMAL_ATTACK:int = 74; // J
        private static const TICK_MS:int = 25;
        private static const DEFAULT_DISTANCE:Number = 45;
        private static const AI_DECISION_INTERVAL:int = 1200;
        private static const AI_ACTION_TTL:int = 900;
        private static const AI_PLAN_TIMEOUT:int = 35000;
        // 本地战术大脑（game-preload → pk-agent-bridge）每 100ms 同步出一个动作。
        private static const BRAIN_INTERVAL:int = 100;
        private static const BRAIN_ACTION_TTL:int = 300;
        private static const X_TOLERANCE:Number = 12;
        private static const Y_TOLERANCE:Number = 12;
        private static const PK_ROOT:int = 1;   // 1V1频道
        private static const PK_SUB:int = 2;    // 第2项
        private static const PK_ROOM_TYPE:int = 2; // 副本编号2 = 初级频道
        private static const FAIR_ROOM_TYPE:int = 54; // 公平约战邀请房间类型
        private static const MATCH_TIMEOUT:int = 90000;
        private static const CREATE_TIMEOUT:int = 30000;
        private var _stage:Stage;
        private var _on:Boolean = false;
        private var _tick:int = -1;
        private var _gd:*;
        private var _kc:*;
        private var _pm:*;
        private var _cfg:*;
        private var _skill:*;
        private var _loading:*;
        private var _move:*;
        private var _rc:*;
        private var _cm:*;
        private var _cvc:*;
        private var _me:*;
        private var _enemy:*;
        private var _map:int;
        private var _moveKey:int;
        private var _attackKey:int;
        private var _attackKeys:Array = [];
        private var _attackReleaseAt:int;
        private var _nextAttackAt:int;
        private var _turnUntil:int;
        private var _skillCursor:int;
        private var _chosenSkill:*;
        private var _retry:Object = {};
        private var _distance:Number = DEFAULT_DISTANCE;
        private var _yOffset:Number = 0;
        private var _jCombo:int = 0;
        private var _soul:int;
        private var _statusChanged:Function;
        private var _inFight:Boolean = false;
        private var _message:String = "已关闭";
        private var _renderAt:int;
        private var _nextActionAt:int = 0;
        private var _matchSince:int = 0;
        private var _createAt:int = 0;
        private var _guideScanAt:int = 0;
        private var _closeEvaluateAt:int = 0;
        private var _eventHooked:Boolean = false;
        private var _matchCount:int = 0;
        private var _evalFound:Boolean = false;
        private var _evalSince:int = 0;
        private var _leaveAt:int = 0;
        private var _leaveRetryAt:int = 0;
        private var _leaveTries:int = 0;
        private var _idleSince:int = 0;
        private var _log:Function;
        private var _showLogAt:int = -10000;
        private var _maxMatches:int = 1;
        private var _aiMode:Boolean = false;
        private var _trackEnemy:Boolean = true;
        private var _fairMode:Boolean = true; // 测试PK：公平约战模式
        private var _kjRange:Number = 120;
        private var _normalHitsBeforeSkill:int = 2;
        private var _pkSkillPriority:Array = [];
        private var _lastDecision:String = "";
        private var _aiProfile:Object = null;
        private var _aiProfileText:String = "";
        private var _aiProfileKey:String = "";
        private var _aiPlan:Object = null;
        private var _aiRequestId:String = "";
        private var _aiRequestAt:int = 0;
        private var _aiNextRequestAt:int = 0;
        private var _aiSequence:int = 0;
        private var _aiRequestPending:Boolean = false;
        private var _aiRequestKind:String = "";
        private var _aiLastAction:Object = null;
        private var _aiLastActionUntil:int = 0;
        private var _aiActionExecuted:Boolean = false;
        private var _aiMatchKey:String = "";
        private var _aiActionHistory:Array = [];
        private var _aiLastObservation:Object = null;
        private var _aiExperienceSent:Boolean = false;
        private var _debugGridWas:Boolean = false;
        private var _debugAttackWas:int = 0;
        private var _debugHurtWas:int = 0;
        private var _debugOverlaysOwned:Boolean = false;
        private var _brainNextAt:int = 0;
        private var _brainFailures:int = 0;
        private var _brainMissing:Boolean = false;
        private var _brainIntent:String = "";
        private var _deactivated:Boolean = false;

        public function mythkF9(stage:Stage, statusChanged:Function = null, log:Function = null)
        {
            _stage = stage;
            _statusChanged = statusChanged;
            _log = log;
            _stage.addEventListener(Event.DEACTIVATE, onDeactivate);
            _stage.addEventListener(Event.ACTIVATE, onActivate);
        }

        public function get running():Boolean { return _on; }
        public function get matchCount():int { return _matchCount; }
        public function get maxMatches():int { return _maxMatches; }
        public function get aiEnabled():Boolean { return _aiMode; }
        public function get trackEnemy():Boolean { return _trackEnemy; }
        public function get lastDecision():String { return _lastDecision; }
        public function get aiPending():Boolean { return _aiRequestPending; }

        public function get statusText():String
        {
            var extra:String = "　局数 " + _matchCount + "/" + _maxMatches
                + "　" + (_aiMode ? "AI" : "离线") + "　" + (_trackEnemy ? "追踪" : "不追踪");
            if (_enemy) extra += "　目标：" + int(_enemy["id"]);
            if (_aiMode && _lastDecision) extra += "　AI:" + _lastDecision;
            return _message + extra;
        }

        public function togglePK():void
        {
            startConfigured(1, false, true);
        }

        public function startConfigured(matches:int, useAI:Boolean, trackEnemy:Boolean):void
        {
            if (_on) { stop("已关闭"); return; }
            _maxMatches = Math.max(1, Math.min(999, matches));
            _aiMode = useAI;
            _trackEnemy = trackEnemy;
            _on = true;
            _inFight = false;
            _me = _enemy = null;
            _retry = {};
            _skillCursor = 0;
            _jCombo = 0;
            _turnUntil = _nextAttackAt = 0;
            _nextActionAt = _matchSince = _createAt = _closeEvaluateAt = _guideScanAt = 0;
            _evalSince = 0;
            _evalFound = false;
            _leaveAt = _leaveRetryAt = _idleSince = 0;
            _leaveTries = 0;
            _matchCount = 0;
            _aiRequestPending = false;
            _aiRequestKind = "";
            _aiRequestId = "";
            _aiPlan = null;
            _aiLastAction = null;
            _aiLastActionUntil = 0;
            _aiActionExecuted = false;
            _aiProfile = null;
            _aiProfileText = "";
            _aiProfileKey = "";
            _aiNextRequestAt = 0;
            _aiActionHistory = [];
            _aiLastObservation = null;
            _aiExperienceSent = false;
            _brainNextAt = _brainFailures = 0;
            _brainMissing = false;
            _brainIntent = "";
            _deactivated = false;
            _normalHitsBeforeSkill = 2;
            _pkSkillPriority = [];
            _lastDecision = _aiMode ? "准备AI计划" : "离线规则";
            if (_tick < 0) _tick = setInterval(tick, TICK_MS);
            hookEvaluateEvent();
            // PK 不启用 J 连段；战斗执行器只使用本模块的 J / KJ / 技能输入。
            JChainBridge.clear();
            status("已开启，" + (_aiMode ? "AI决策+本地安全执行" : "离线规则")
                + "，目标" + _maxMatches + "局，" + (_trackEnemy ? "追踪敌人" : "不主动追踪"));
        }

        // 测试PK（公平约战模式）：roomType=54，不走匹配，创建房间后等待对手加入，房主点准备→开始游戏
        public function startTestConfigured(matches:int, useAI:Boolean, trackEnemy:Boolean, fairMode:Boolean):void
        {
            if (_on) { stop("已关闭"); return; }
            _maxMatches = Math.max(1, Math.min(999, matches));
            _aiMode = useAI;
            _trackEnemy = trackEnemy;
            _fairMode = fairMode; // 新增：是否使用公平约战模式
            _on = true;
            _inFight = false;
            _me = _enemy = null;
            _retry = {};
            _skillCursor = 0;
            _jCombo = 0;
            _turnUntil = _nextAttackAt = 0;
            _nextActionAt = _matchSince = _createAt = _closeEvaluateAt = _guideScanAt = 0;
            _evalSince = 0;
            _evalFound = false;
            _leaveAt = _leaveRetryAt = _idleSince = 0;
            _leaveTries = 0;
            _matchCount = 0;
            _aiRequestPending = false;
            _aiRequestKind = "";
            _aiRequestId = "";
            _aiPlan = null;
            _aiLastAction = null;
            _aiLastActionUntil = 0;
            _aiActionExecuted = false;
            _aiProfile = null;
            _aiProfileText = "";
            _aiProfileKey = "";
            _aiNextRequestAt = 0;
            _aiActionHistory = [];
            _aiLastObservation = null;
            _aiExperienceSent = false;
            _brainNextAt = _brainFailures = 0;
            _brainMissing = false;
            _brainIntent = "";
            _deactivated = false;
            _normalHitsBeforeSkill = 2;
            _pkSkillPriority = [];
            _lastDecision = _aiMode ? "准备AI计划" : "离线规则";
            if (_tick < 0) _tick = setInterval(tick, TICK_MS);
            hookEvaluateEvent();
            JChainBridge.clear();
            var modeStr:String = _fairMode ? "公平约战" : "校场匹配";
            status("已开启(测试PK-" + modeStr + ")，" + (_aiMode ? "AI决策+本地安全执行" : "离线规则")
                + "，目标" + _maxMatches + "局，" + (_trackEnemy ? "追踪敌人" : "不主动追踪"));
        }

        private function resolve():Boolean
        {
            if (!_gd) _gd = def("data.GameData");
            if (!_kc) _kc = def("control.KeyControl");
            if (!_pm) _pm = def("data.player.PlayerModel");
            if (!_cfg) _cfg = def("cfg.staticCFG");
            var cls:*;
            if (!_skill)
            {
                cls = def("control.player.me.SkillMeActControl");
                if (cls) _skill = cls["getInstance"]();
            }
            if (!_loading)
            {
                cls = def("ui.loading.FightLoadingControl");
                if (cls) _loading = cls["getInstance"]();
            }
            if (!_move)
            {
                cls = def("control.player.me.KeyMoveMeControl");
                if (cls) _move = cls["getInstance"]();
            }
            if (!_rc)
            {
                cls = def("control.room.RoomControl");
                if (cls) _rc = cls["getInstance"]();
            }
            if (!_cm)
            {
                cls = def("control.compete.CompeteModule");
                if (cls) _cm = cls["getInstance"]();
            }
            return _gd && _kc && _pm && _cfg && _skill && _loading && _move;
        }

        private function tick():void
        {
            try { update(); }
            catch (error:Error) { status("运行异常: " + error.message); }
        }

        private function update():void
        {
            if (!_on || !resolve()) return;
            var now:int = getTimer();
            if (!_eventHooked) hookEvaluateEvent();
            if (_deactivated) closeDeactivePanel();
            killGuideOverlay(now);
            if (_attackKey && now >= _attackReleaseAt) releaseAttack();
            if (_closeEvaluateAt && now >= _closeEvaluateAt)
            {
                _closeEvaluateAt = 0;
                closeEvaluatePanel();
            }
            if (_leaveAt && now >= _leaveAt)
            {
                _leaveAt = 0;
                _leaveTries++;
                _leaveRetryAt = now + 10000;
                sendCompeteLeave();
            }
            else if (_leaveRetryAt && now >= _leaveRetryAt)
            {
                _leaveRetryAt = 0;
                if (Boolean(_cfg["isPkMode"]))
                {
                    if (_leaveTries >= 6)
                    {
                        stop("多次离开竞技场失败，请手动退出");
                        return;
                    }
                    _leaveTries++;
                    _leaveRetryAt = now + 10000;
                    try { if (_rc) _rc["requestLeaveRoom"](); } catch (error:Error) { }
                    status("再次离开竞技场(第" + _leaveTries + "次)");
                }
            }
            var me:* = _gd["me"];
            var inFight:Boolean = Boolean(_cfg["isPkMode"]) && me != null
                && Boolean(_loading["checkLoadingComplete"]());
            if (inFight)
            {
                if (!_inFight)
                {
                    _inFight = true;
                    _matchCount++;
                    _idleSince = 0;
                    _aiProfile = null;
                    _aiProfileText = "";
                    _aiProfileKey = "";
                    _aiPlan = null;
                    _aiMatchKey = String(new Date().time) + "-" + _matchCount;
                    _aiRequestPending = false;
                    _aiRequestId = "";
                    _aiRequestKind = "";
                    _aiLastAction = null;
                    _aiActionExecuted = false;
                    _aiNextRequestAt = 0;
                    _aiActionHistory = [];
                    status("进入战斗");
                }
                if (dead(me))
                {
                    releaseKeys();
                    show("已阵亡，等待结算");
                    bumpIdle(now, true);
                    return;
                }
                fightTick(now, me);
                if (!_enemy) bumpIdle(now, false);
                else _idleSince = 0;
                return;
            }
            if (_inFight)
            {
                if (_aiMode) finishPKExperience(now);
                _aiRequestPending = false;
                _aiRequestId = "";
                _aiRequestKind = "";
                _aiLastAction = null;
                _inFight = false;
                clearTarget();
                _nextActionAt = now + 1500;
                _matchSince = 0;
                _leaveAt = _leaveRetryAt = 0;
                _leaveTries = 0;
                _idleSince = 0;
                if (_matchCount >= _maxMatches)
                {
                    stop("已完成 " + _matchCount + "/" + _maxMatches + " 局");
                    return;
                }
                status("本场结束，准备下一场");
            }
            lobbyTick(now);
        }

        // 战斗卡死（长时间没有可打目标）时主动离开竞技场，避免循环停摆
        private function bumpIdle(now:int, deadFlag:Boolean):void
        {
            // 阵亡可能只是回合间歇，给更长的容忍时间。
            var limit:int = deadFlag ? 45000 : 20000;
            if (!_idleSince) _idleSince = now;
            else if (now - _idleSince > limit)
            {
                _idleSince = 0;
                scheduleLeave(now, 0);
            }
        }

        private function scheduleLeave(now:int, delay:int):void
        {
            if (_leaveAt || _leaveRetryAt) return;
            _leaveAt = now + delay;
        }

        private function sendCompeteLeave():void
        {
            var sent:Boolean = false;
            try
            {
                if (!_cm)
                {
                    var cls:* = def("control.compete.CompeteModule");
                    if (cls) _cm = cls["getInstance"]();
                }
                if (_cm) { _cm["requestLeave"](); sent = true; }
            }
            catch (error:Error) { }
            if (!sent)
            {
                try { if (_rc) _rc["requestLeaveRoom"](); } catch (error2:Error) { }
            }
            status("离开竞技场(第" + _leaveTries + "次)");
        }

        // ===== 大厅循环 =====
        private function lobbyTick(now:int):void
        {
            if (!_rc) return;
            var sd:* = _rc["stateData"];
            if (!sd) return;

            // 公平约战模式：不走匹配，直接创建房间(类型54)，房主点准备→开始
            if (_fairMode)
            {
                lobbyTickFair(now, sd);
                return;
            }

            // 原有校场匹配逻辑
            if (Boolean(sd["isStartMatch"]))
            {
                if (!_matchSince) _matchSince = now;
                if (now - _matchSince > MATCH_TIMEOUT)
                {
                    _matchSince = 0;
                    try { _rc["requestStopMatch"](); } catch (error:Error) { }
                    _nextActionAt = now + 4000;
                    status("匹配超时，重新开始");
                    return;
                }
                show("匹配中…");
                return;
            }
            _matchSince = 0;
            if (Boolean(sd["nowIsInRoom"]) || Boolean(sd["isInRoom"]))
            {
                if (!Boolean(sd["isInRoom"]))
                {
                    if (!_createAt) _createAt = now;
                    if (now - _createAt > CREATE_TIMEOUT)
                    {
                        try { sd["isInRoom"] = false; } catch (error2:Error) { }
                        _createAt = 0;
                        _nextActionAt = now + 5000;
                        status("建房超时，重新尝试");
                        return;
                    }
                    show("等待建房确认");
                    return;
                }
                _createAt = 0;
                if (now < _nextActionAt) { show("房间就绪"); return; }
                if (Boolean(sd["isRoomOwner"]))
                {
                    if (_cm && !Boolean(_cm["isPKOpen"]))
                    {
                        show("校场维护中，等待开放");
                        return;
                    }
                    if (!canEnterChannel())
                    {
                        show("擂台等级不符合该频道");
                        return;
                    }
                    try { _rc["requestStartMatch"](); } catch (error3:Error) { }
                    _nextActionAt = now + 4000;
                    status("已开始匹配");
                    return;
                }
                _nextActionAt = now + 3000;
                show("等待房主开始");
                return;
            }
            if (now < _nextActionAt) { show("准备进入校场"); return; }
            if (!canEnterChannel())
            {
                show("擂台等级不符合初级频道");
                return;
            }
            _nextActionAt = now + 6000;
            try
            {
                _rc["openAllPkRoomListPanel"](PK_ROOT, PK_SUB);
                _rc["setRoomType"](PK_ROOM_TYPE);
                _rc["requestCreatRoom"](PK_ROOM_TYPE, String(_gd["me"]["name"]) + "的房间", "");
            }
            catch (error4:Error) { }
            status("创建初级频道房间(副本" + PK_ROOM_TYPE + ")");
        }

        // 公平约战大厅逻辑：roomType=54
        private function lobbyTickFair(now:int, sd:*):void
        {
            // 已在匹配/战斗状态不处理
            if (Boolean(sd["isStartMatch"])) return;

            var roomType:int = int(sd["roomType"] || 0);
            var inRoom:Boolean = Boolean(sd["isInRoom"]) || Boolean(sd["nowIsInRoom"]);
            var isOwner:Boolean = Boolean(sd["isRoomOwner"]);

            // 已在房间内
            if (inRoom)
            {
                if (!Boolean(sd["isInRoom"]))
                {
                    if (!_createAt) _createAt = now;
                    if (now - _createAt > CREATE_TIMEOUT)
                    {
                        try { sd["isInRoom"] = false; } catch (error2:Error) { }
                        _createAt = 0;
                        _nextActionAt = now + 5000;
                        status("建房超时，重新尝试");
                        return;
                    }
                    show("等待建房确认");
                    return;
                }

                // 刚进入房间：强制刷新面板以更新文本（修复"决斗王PK"显示问题）
                if (!_createAt)
                {
                    _createAt = now; // 复用_createAt标记已触发过刷新
                    try { _rc["refresh"](); } catch (e:Error) { }
                    status("已进入房间，刷新面板...");
                }

                // 房主（owner, state=2）：不需要点准备，直接等对手加入 → 点开始游戏
                if (isOwner)
                {
                    var playerCount:int = int(sd["playerCount"] || 0);
                    var myState:int = int(sd["state"] || 0); // 2=房主

                    if (playerCount < 2)
                    {
                        show("等待对手加入(" + playerCount + "/2)… state=" + myState);
                        return;
                    }

                    // 两人都在房间，直接开始游戏（房主直接调用 requestStartMatch）
                    if (now >= _nextActionAt)
                    {
                        try { _rc["requestStartMatch"](); } catch (e:Error) { }
                        _nextActionAt = now + 4000;
                        status("对手已加入，房主开始游戏 state=" + myState);
                    }
                    return;
                }
                else
                {
                    // 非房主（客人）：进入房间后自动点准备，等待房主开始
                    var guestReady:Boolean = Boolean(sd["isReady"]);
                    var guestState:int = int(sd["state"] || 0); // 0=未准备, 1=已准备
                    if (!guestReady)
                    {
                        if (now >= _nextActionAt)
                        {
                            try { _rc["requestChangeReadyState"](1); } catch (e:Error) { }
                            _nextActionAt = now + 2000;
                            status("客人点准备 state=" + guestState + "->1");
                        }
                        return;
                    }
                    // 已准备，等待房主开始
                    show("已准备 state=" + guestState + "，等待房主开始游戏…");
                    return;
                }
            }

            // 不在房间：创建公平约战房间(类型54)
            if (now < _nextActionAt) { show("准备创建公平约战房间"); return; }

            // 检查公平约战灵魂资格
            try
            {
                var frc:* = def("newFunc.fairRace.FairRaceControl");
                if (frc)
                {
                    var frcInst:* = frc["getInstance"]();
                    if (frcInst && !Boolean(frcInst["checkFairSoul"]()))
                    {
                        status("公平约战：当前武魂不符合条件");
                        _nextActionAt = now + 10000;
                        return;
                    }
                }
            }
            catch (e:Error) { }

            _nextActionAt = now + 6000;
            try
            {
                // 直接创建房间类型54，不需要打开房间列表面板
                _rc["requestCreatRoom"](FAIR_ROOM_TYPE, String(_gd["me"]["name"]) + "的公平约战房", "");
            }
            catch (error4:Error) { }
            status("创建公平约战房间(类型" + FAIR_ROOM_TYPE + ")");
        }

        private function canEnterChannel():Boolean
        {
            var cls:* = def("control.compete.CompeteChannelDataControl");
            if (!cls) return true;
            var cdc:* = cls["getInstance"]();
            if (!cdc) return true;
            var ok:Boolean = true;
            try
            {
                if (!cdc["checkCanEnter"](PK_ROOM_TYPE)) ok = false;
                else if (!cdc["curSoulCanEnter"](PK_ROOM_TYPE)) ok = false;
            }
            catch (error:Error) { return true; }
            return ok;
        }

        private function hookEvaluateEvent():void
        {
            if (_eventHooked) return;
            var g:* = def("cfg.Global");
            if (!g) return;
            var bus:* = g["g_LocalEvents"];
            if (!bus) return;
            try
            {
                bus.addEventListener("EVALUATE_PANEL_OPEN", onEvaluateOpen);
                _eventHooked = true;
            }
            catch (error:Error) { }
        }

        private function onEvaluateOpen(event:Event):void
        {
            if (!_on) return;
            var now:int = getTimer();
            _closeEvaluateAt = now + 1500;
            scheduleLeave(now, 3500);
        }

        private function closeEvaluatePanel():void
        {
            try
            {
                if (!_cvc)
                {
                    var cls:* = def("control.compete.CompeteViewControl");
                    if (cls) _cvc = cls["getInstance"]();
                }
                if (_cvc) _cvc["hideCompeteEvaluate"]();
            }
            catch (error:Error) { }
        }

        // ===== 战斗 =====
        private function fightTick(now:int, me:*):void
        {
            if (_me !== me || _map != int(me["mapID"]) || _soul != int(me["soulID"]))
            {
                clearTarget();
                _me = me;
                _map = int(me["mapID"]);
                _soul = int(me["soulID"]);
                readAttackPosition();
            }
            if (_enemy && (_pm["m_playerList"]["getPlayer"](int(_enemy["id"])) !== _enemy ||
                dead(_enemy) || int(_enemy["mapID"]) != _map || int(_enemy["social"]) == int(me["social"])))
            {
                releaseKeys();
                _enemy = null;
                _jCombo = 0;
            }
            if (!_enemy) _enemy = nearestEnemy();
            if (!_enemy) { releaseKeys(); show("等待敌人"); return; }
            if (_attackKey) return;
            if (_turnUntil > now) return;
            if (_turnUntil) { setMove(0); _turnUntil = 0; }

            var mx:Number = Number(me["x"]);
            var my:Number = Number(me["y"]);
            var ex:Number = Number(_enemy["x"]);
            var ey:Number = Number(_enemy["y"]);
            var facing:int = ex > mx ? 1 : (ex < mx ? -1 : (Number(_enemy["panelDir"]) < 0 ? -1 : 1));
            var desiredX:Number = ex - facing * _distance;
            var desiredY:Number = ey - _yOffset;
            var dx:Number = desiredX - mx;
            var dy:Number = desiredY - my;
            var actualX:Number = Math.abs(ex - mx);
            var actualY:Number = Math.abs(ey - my);
            if (_aiMode)
            {
                if (!_aiProfile) preparePKProfile(me, _enemy);
                requestPKDecision(now, me, _enemy);
                brainTick(now, me, _enemy);
                if (applyPKAIDecision(now, me, _enemy)) return;
            }
            if (actualY <= Y_TOLERANCE && actualX > _distance + X_TOLERANCE
                && actualX <= _kjRange && now >= _nextAttackAt)
            {
                var kjFacing:int = ex >= mx ? 1 : -1;
                if (int(me["panelDir"]) != kjFacing)
                {
                    setMove(int(_kc[kjFacing > 0 ? "gMoveRightCode" : "gMoveLeftCode"]));
                    setMove(0);
                    _turnUntil = now + 35;
                    show("KJ前调整朝向");
                    return;
                }
                setMove(0);
                pressKJ(now);
                _jCombo++;
                show("KJ远距普攻 " + _jCombo + "/2");
                return;
            }
            if (!_trackEnemy && (Math.abs(dy) > Y_TOLERANCE || Math.abs(dx) > X_TOLERANCE))
            {
                setMove(0);
                show("追踪关闭，等待进入攻击范围");
                return;
            }
            if (Math.abs(dy) > Y_TOLERANCE)
            {
                setMove(int(_kc[dy > 0 ? "gMoveDownCode" : "gMoveUpCode"]));
                show("追进射程");
                return;
            }
            if (Math.abs(dx) > X_TOLERANCE)
            {
                setMove(int(_kc[dx > 0 ? "gMoveRightCode" : "gMoveLeftCode"]));
                show("追进射程");
                return;
            }
            setMove(0);
            var attackFacing:int = ex >= mx ? 1 : -1;
            if (int(me["panelDir"]) != attackFacing)
            {
                setMove(int(_kc[attackFacing > 0 ? "gMoveRightCode" : "gMoveLeftCode"]));
                setMove(0);
                _turnUntil = now + 35;
                show("朝向敌人");
                return;
            }
            if (now < _nextAttackAt) return;
            var key:int = _jCombo >= _normalHitsBeforeSkill ? readySkillKey(now) : 0;
            if (key)
            {
                _retry[key] = now + 600;
                pressAttack(key, now);
                _jCombo = 0;
                show("释放技能");
                return;
            }
            pressAttack(NORMAL_ATTACK, now);
            _jCombo++;
            if (_jCombo >= 4)
            {
                _jCombo = 0;
                _nextAttackAt += 140;
                show("J 普攻 4/4");
                return;
            }
            show("J 普攻 " + _jCombo + "/4");
        }

        private function preparePKProfile(me:*, enemy:*):void
        {
            var keyNames:Array = ["gAttack_1Code", "gAttack_2Code", "gAttack_3Code",
                "gAttack_4Code", "gAttack_5Code", "gAttack_6Code"];
            var slots:Array = [];
            var signature:Array = [];
            for (var slot:int = 0; slot < keyNames.length; slot++)
            {
                var key:int = int(_kc[keyNames[slot]]);
                var items:Array = [];
                var ids:* = key > 0 ? _skill["getSkillArrByKeyCode"](key, false) : null;
                if (ids)
                {
                    for each (var sid:int in ids)
                    {
                        var data:* = _gd["g_skillList"]["getSkill"](sid);
                        if (!data) continue;
                        items.push({
                            id:int(read(data, "id", sid)),
                            name:String(read(data, "name", "")),
                            type:int(read(data, "type", 0)),
                            castByKey:Boolean(read(data, "castByKey", false)),
                            hitTestMethod:int(read(data, "hitTestMethod", 0)),
                            x:Number(read(data, "x", 0)),
                            y:Number(read(data, "y", 0)),
                            rangeX:Number(read(data, "rangeX", 0)),
                            rangeY:Number(read(data, "rangeY", 0)),
                            rangeZ:Number(read(data, "rangeZ", 0)),
                            rangeR:Number(read(data, "rangeR", 0)),
                            hitDelay:int(read(data, "hitDelay", 0)),
                            coolTime:Number(read(data, "coolTime", 0)),
                            consumeMP:Number(read(data, "consumeMP", 0)),
                            consumeType:int(read(data, "consumeType", 0)),
                            prevAction:String(read(data, "prevAction", "")),
                            nextSkill:String(read(data, "nextSkill", ""))
                        });
                        signature.push((slot + 1) + ":" + sid);
                    }
                }
                slots.push({slot:slot + 1, keyName:keyNames[slot], skills:items});
            }
            _aiProfile = {
                soulId:int(me["soulID"]),
                level:int(read(me, "level", 0)),
                stats:{
                    hpMax:Number(read(me, "maxHP", 0)), mpMax:Number(read(me, "maxMP", 0)),
                    attack:Number(read(me, "attack", read(me, "atk", 0))),
                    defense:Number(read(me, "defense", read(me, "def", 0))),
                    agility:Number(read(me, "agility", 0))
                },
                movement:{left:int(_kc["gMoveLeftCode"]),right:int(_kc["gMoveRightCode"]),
                    up:int(_kc["gMoveUpCode"]),down:int(_kc["gMoveDownCode"]),jump:int(_kc["gJump_Code"])},
                slots:slots,
                enemy:{soulId:enemy ? int(read(enemy, "soulID", 0)) : 0,
                    level:enemy ? int(read(enemy, "level", 0)) : 0}
            };
            _aiProfileText = JsonCompat.stringify(_aiProfile);
            // 方案按对位缓存：我方武魂+技能配置+敌方武魂。
            _aiProfileKey = "pk-s" + int(me["soulID"]) + "-e" + int(_aiProfile.enemy.soulId)
                + "-l" + int(read(me, "level", 0)) + "-" + pkHash(_aiProfileText);
            _aiMatchKey = String(new Date().time) + "-" + _matchCount;
            _aiPlan = null;
            _lastDecision = "正在查询/生成技能方案";
            _aiNextRequestAt = 0;
            _aiActionHistory = [];
            _aiExperienceSent = false;
        }

        private function pkHash(text:String):String
        {
            var h:uint = 2166136261;
            for (var i:int = 0; i < text.length; i++)
                h = uint((h ^ text.charCodeAt(i)) * 16777619);
            return h.toString(16);
        }

        private function requestPK(action:String, payload:Object, now:int):void
        {
            if (!_aiMode || _aiRequestPending || !ExternalInterface.available) return;
            _aiSequence++;
            _aiRequestId = _aiMatchKey + "-" + _aiSequence;
            _aiRequestKind = action;
            payload.kind = "pk";
            payload.action = action;
            payload.requestId = _aiRequestId;
            payload.profileKey = _aiProfileKey;
            payload.matchKey = _aiMatchKey;
            if (_aiProfile) payload.enemySoulId = int(_aiProfile.enemy.soulId);
            _aiRequestPending = true;
            _aiRequestAt = now;
            _aiNextRequestAt = now + AI_DECISION_INTERVAL;
            try
            {
                ExternalInterface.call("mytPKAIRequest", _aiRequestId, JsonCompat.pack(payload));
                status(action == "plan" ? "AI分析技能/连招" : "AI PK决策中");
            }
            catch (error:Error)
            {
                _aiRequestPending = false;
                _lastDecision = "客户端AI桥接失败";
                status("AI接口失败，使用离线规则");
                if (_log != null) _log("[PK AI] request failed " + error.message);
            }
        }

        private function requestPKDecision(now:int, me:*, enemy:*):void
        {
            if (!_aiMode) return;
            if (_aiRequestPending && now - _aiRequestAt > (_aiRequestKind == "plan" ? AI_PLAN_TIMEOUT : 6000))
            {
                _aiRequestPending = false;
                _lastDecision = "AI请求超时，离线规则接管";
                if (_log != null) _log("[PK AI] request timeout id=" + _aiRequestId);
                _aiNextRequestAt = now + 500;
            }
            if (_aiRequestPending || now < _aiNextRequestAt) return;
            if (!_aiProfile) preparePKProfile(me, enemy);
            if (!_aiPlan)
            {
                requestPK("plan", {profile:_aiProfile,profileText:_aiProfileText,
                    mySoulId:int(me["soulID"])}, now);
                return;
            }
            // 有本地战术大脑时逐帧动作由它负责，不再每 1.2 秒请求一次远程模型。
            if (!_brainMissing) return;
            _aiLastObservation = pkObservation(now, me, enemy);
            requestPK("act", {plan:_aiPlan,state:_aiLastObservation}, now);
        }

        public function acceptAIResult(requestId:String, resultJson:String):void
        {
            if (!_aiMode || !_aiRequestPending || String(requestId || "") != _aiRequestId) return;
            _aiRequestPending = false;
            try
            {
                var result:Object = JsonCompat.unpack(String(resultJson || "{}"));
                if (!Boolean(result["ok"]))
                {
                    _lastDecision = String(result["error"] || "AI暂不可用");
                    _aiNextRequestAt = getTimer() + 1000;
                    status("AI决策失败，离线规则继续");
                    if (_log != null) _log("[PK AI] result error request=" + requestId + " " + _lastDecision);
                    return;
                }
                if (_aiRequestKind == "plan")
                {
                    _aiPlan = result["plan"];
                    if (!_aiPlan) throw new Error("AI技能方案为空");
                    _kjRange = Math.max(60, Math.min(220, Number(_aiPlan["kjRange"]) || 120));
                    _normalHitsBeforeSkill = Math.max(1, Math.min(5,
                        int(_aiPlan["normalHitsBeforeSkill"]) || 2));
                    _pkSkillPriority = [];
                    var planSlots:* = _aiPlan["prioritySlots"];
                    if (planSlots is Array)
                    {
                        for each (var planSlot:* in planSlots)
                        {
                            var planSlotNum:int = int(planSlot);
                            if (planSlotNum >= 1 && planSlotNum <= 6
                                && _pkSkillPriority.indexOf(planSlotNum) < 0
                                && hasConfiguredSkill(planSlotNum))
                                _pkSkillPriority.push(planSlotNum);
                        }
                    }
                    var matchup:* = result["matchup"];
                    _lastDecision = String(result["source"] || "AI") + "对位方案已就绪"
                        + (matchup ? "(" + String(matchup["mySoul"]) + "→" + String(matchup["enemySoul"]) + ")" : "");
                    _aiNextRequestAt = getTimer() + 200;
                    if (_log != null) _log("[PK AI] plan ready source=" + String(result["source"] || "AI")
                        + " profile=" + _aiProfileKey);
                }
                else if (_aiRequestKind == "act")
                {
                    _aiLastAction = result["action"];
                    if (!_aiLastAction) throw new Error("AI动作为空");
                    _aiLastActionUntil = getTimer() + AI_ACTION_TTL;
                    _aiActionExecuted = false;
                    _lastDecision = String(_aiLastAction["attack"] || "wait")
                        + " slot=" + int(_aiLastAction["skillSlot"]);
                    _aiNextRequestAt = getTimer() + AI_DECISION_INTERVAL;
                    _aiActionHistory.push({
                        attack:String(_aiLastAction["attack"] || "wait"),
                        slot:int(_aiLastAction["skillSlot"]),
                        dx:int(_aiLastAction["moveX"]),dy:int(_aiLastAction["moveY"])
                    });
                    if (_aiActionHistory.length > 80) _aiActionHistory.shift();
                    if (_log != null) _log("[PK AI] action=" + _lastDecision);
                }
                status("AI " + _lastDecision);
            }
            catch (error:Error)
            {
                _lastDecision = "AI响应无效";
                _aiNextRequestAt = getTimer() + 1000;
                status("AI响应无效，离线规则继续");
                if (_log != null) _log("[PK AI] invalid response " + error.message);
            }
        }

        private function pkObservation(now:int, me:*, enemy:*):Object
        {
            var gd:* = _gd;
            var dx:Number = Number(enemy["x"]) - Number(me["x"]);
            var dy:Number = Number(enemy["y"]) - Number(me["y"]);
            var ready:Array = [];
            var fields:Array = ["gAttack_1Code","gAttack_2Code","gAttack_3Code",
                "gAttack_4Code","gAttack_5Code","gAttack_6Code"];
            for (var slot:int = 1; slot <= fields.length; slot++)
            {
                var key:int = int(_kc[fields[slot - 1]]);
                var ids:* = key > 0 ? _skill["getSkillArrByKeyCode"](key, false) : null;
                if (!ids) continue;
                for each (var sid:int in ids)
                {
                    var data:* = gd["g_skillList"]["getSkill"](sid);
                    if (usable(data))
                    {
                        ready.push({slot:slot,id:sid,name:String(read(data,"name","")),
                            x:Number(read(data,"x",0)),y:Number(read(data,"y",0)),
                            rangeX:Number(read(data,"rangeX",0)),rangeY:Number(read(data,"rangeY",0)),
                            rangeR:Number(read(data,"rangeR",0)),hitTestMethod:int(read(data,"hitTestMethod",0))});
                        break;
                    }
                }
            }
            // 敌方当前技能的名称/范围：战术大脑据此判断要不要躲、往哪躲。
            var enemySkillId:int = int(enemy["curSkillID"]);
            var enemySkill:* = null;
            try
            {
                if (enemySkillId > 0 && gd["g_skillAll"]) enemySkill = gd["g_skillAll"]["getSkill"](enemySkillId);
            }
            catch (skillError:Error) { enemySkill = null; }
            return {
                matchKey:_aiMatchKey, round:_matchCount, now:now,
                me:{id:int(me["id"]),soul:int(me["soulID"]),x:Number(me["x"]),y:Number(me["y"]),
                    hp:Number(me["HP"]),maxHp:Number(me["maxHP"]),mp:Number(me["MP"]),maxMp:Number(me["maxMP"]),
                    act:int(me["actID"]),skill:int(me["curSkillID"]),face:int(me["panelDir"]),
                    height:Number(read(me,"h",0)),stiff:Boolean(read(me,"stiff",false)),
                    hurtX:Number(read(me,"xRange",0)),hurtY:Number(read(me,"yRange",0))},
                enemy:{id:int(enemy["id"]),soul:int(read(enemy,"soulID",0)),x:Number(enemy["x"]),y:Number(enemy["y"]),
                    hp:Number(enemy["HP"]),maxHp:Number(enemy["maxHP"]),act:int(enemy["actID"]),
                    skill:enemySkillId,face:int(enemy["panelDir"]),
                    skillName:enemySkill ? String(read(enemySkill,"name","")) : "",
                    skillRangeX:enemySkill ? Math.abs(Number(read(enemySkill,"x",0)) + Number(read(enemySkill,"rangeX",0))) : 0,
                    skillRangeY:enemySkill ? Number(read(enemySkill,"rangeY",0)) : 0,
                    height:Number(read(enemy,"h",0)),stiff:Boolean(read(enemy,"stiff",false)),
                    hurtX:Number(read(enemy,"xRange",0)),hurtY:Number(read(enemy,"yRange",0))},
                relative:{dx:dx,dy:dy,distance:Math.sqrt(dx*dx+dy*dy)},
                canTrack:_trackEnemy, kjRange:_kjRange, jRange:_distance,
                attackReady:now >= _nextAttackAt,
                readySkills:ready,grid:pkGridWindow(me,7),hazards:pkHazards(me,gd)
            };
        }

        private function pkGridWindow(me:*, radius:int):Object
        {
            try
            {
                var cls:* = def("control.map.MapGridControl");
                var grid:* = cls ? cls["getInstance"]() : null;
                var cw:int = grid ? int(grid["mapGridW"]) : 0;
                var ch:int = grid ? int(grid["mapGridH"]) : 0;
                if (!grid || !grid["m_mapGridBtd"] || cw <= 0 || ch <= 0) return {available:false};
                var cx:int = Math.floor(Number(me["x"]) / cw);
                var cy:int = Math.floor(Number(me["y"]) / ch);
                var rows:Array = [];
                for (var gy:int = -radius; gy <= radius; gy++)
                {
                    var row:String = "";
                    for (var gx:int = -radius; gx <= radius; gx++)
                    {
                        var cell:int = int(grid["getCellValue"](cx + gx, cy + gy));
                        row += cell >= 0 && cell <= 3 ? String(cell) : "1";
                    }
                    rows.push(row);
                }
                return {available:true,originX:cx-radius,originY:cy-radius,cellWidth:cw,cellHeight:ch,rows:rows};
            }
            catch (error:Error) { return {available:false}; }
            return {available:false};
        }

        private function pkHazards(me:*, gd:*):Array
        {
            var result:Array = [];
            try
            {
                var values:* = gd["g_shootList"]["getValues"]();
                for each (var shot:* in values)
                {
                    if (!shot || int(shot["social"]) == 0 || int(shot["social"]) == int(me["social"])
                        || Number(shot["showDelayTime"]) > 0) continue;
                    if (Math.abs(Number(shot["x"]) - Number(me["x"])) > 900
                        || Math.abs(Number(shot["y"]) - Number(me["y"])) > 400) continue;
                    result.push({x:Number(shot["x"]),y:Number(shot["y"]),
                        vx:Number(shot["speedX"])*int(shot["dir"]),vy:Number(shot["speedY"]),
                        rangeX:Number(shot["rangeX"]),rangeY:Number(shot["rangeY"]),rangeZ:Number(shot["rangeZ"])});
                    if (result.length >= 16) break;
                }
            }
            catch (error:Error) { }
            return result;
        }

        // 同步调用 preload 的本地战术大脑；返回值与远程 act 同一套动作白名单，
        // 仍由 applyPKAIDecision 做范围/碰撞/冷却校验。连续拿不到返回值说明是旧版
        // 登录器（没有 mytPKBrainTick），退回每 1.2 秒请求一次远程模型。
        private function brainTick(now:int, me:*, enemy:*):void
        {
            if (!_aiMode || _brainMissing || now < _brainNextAt || !ExternalInterface.available) return;
            _brainNextAt = now + BRAIN_INTERVAL;
            var reply:* = null;
            try { reply = ExternalInterface.call("mytPKBrainTick", JsonCompat.pack(pkObservation(now, me, enemy))); }
            catch (error:Error) { reply = null; }
            if (reply == null || String(reply) == "" || String(reply) == "null")
            {
                if (++_brainFailures >= 10)
                {
                    _brainMissing = true;
                    _lastDecision = "本地战术大脑不可用，改用远程决策";
                    if (_log != null) _log("[PK大脑] mytPKBrainTick 无返回，改用远程 act");
                }
                return;
            }
            try
            {
                var result:Object = JsonCompat.unpack(String(reply));
                var a:Object = result ? result["action"] : null;
                if (!result || !Boolean(result["ok"]) || !a) return;
                _brainFailures = 0;
                var attack:String = String(a["attack"] || "wait");
                if (attack != "j" && attack != "kj" && attack != "skill") attack = "wait";
                _aiLastAction = {
                    moveX:Math.max(-1, Math.min(1, int(a["moveX"]))),
                    moveY:Math.max(-1, Math.min(1, int(a["moveY"]))),
                    attack:attack, skillSlot:attack == "skill" ? int(a["skillSlot"]) : 0
                };
                _aiLastActionUntil = now + BRAIN_ACTION_TTL;
                _aiActionExecuted = false;
                var label:String = String(a["reason"] || a["intent"] || attack);
                if (label != _brainIntent)
                {
                    _brainIntent = label;
                    _lastDecision = label;
                    _aiActionHistory.push({attack:attack, slot:int(_aiLastAction["skillSlot"]),
                        dx:int(_aiLastAction["moveX"]), dy:int(_aiLastAction["moveY"])});
                    if (_aiActionHistory.length > 80) _aiActionHistory.shift();
                }
            }
            catch (parseError:Error)
            {
                if (_log != null) _log("[PK大脑] 返回无法解析 " + parseError.message);
            }
        }

        private function applyPKAIDecision(now:int, me:*, enemy:*):Boolean
        {
            var action:Object = _aiLastAction as Object;
            if (!_aiMode || !action || now > _aiLastActionUntil) return false;
            var actualX:Number = Math.abs(Number(enemy["x"]) - Number(me["x"]));
            var actualY:Number = Math.abs(Number(enemy["y"]) - Number(me["y"]));
            var mx:int = int(action["moveX"]), my:int = int(action["moveY"]);
            // 关闭追踪时，模型仍可做近身闪避，但不能隔场追人。
            if (!_trackEnemy && actualX > _kjRange) { mx = 0; my = 0; }
            var moveKey:int = 0;
            if (Math.abs(mx) >= Math.abs(my) && mx != 0)
                moveKey = int(_kc[mx > 0 ? "gMoveRightCode" : "gMoveLeftCode"]);
            else if (my != 0)
                moveKey = int(_kc[my > 0 ? "gMoveDownCode" : "gMoveUpCode"]);
            if (moveKey > 0)
            {
                var gridCls:* = def("control.map.MapGridControl");
                var grid:* = gridCls ? gridCls["getInstance"]() : null;
                if (grid && grid["m_mapGridBtd"])
                {
                    var tx:Number = Number(me["x"]) + (mx ? mx * 24 : 0);
                    var ty:Number = Number(me["y"]) + (my ? my * 18 : 0);
                    if (!grid["checkCanMove"](tx, ty)) moveKey = 0;
                }
            }
            setMove(moveKey);
            var attack:String = String(action["attack"] || "wait");
            if (attack == "wait")
            {
                _aiActionExecuted = true;
                show("AI观察/等待");
                return true;
            }
            if (_aiActionExecuted || now < _nextAttackAt) return true;
            var facing:int = Number(enemy["x"]) >= Number(me["x"]) ? 1 : -1;
            if (int(me["panelDir"]) != facing)
            {
                setMove(int(_kc[facing > 0 ? "gMoveRightCode" : "gMoveLeftCode"]));
                setMove(0);
                _turnUntil = now + 35;
                _aiActionExecuted = true;
                return true;
            }
            if (attack == "j")
            {
                if (actualX <= _distance + X_TOLERANCE && actualY <= Y_TOLERANCE)
                {
                    pressAttack(NORMAL_ATTACK, now);
                    _jCombo++;
                    _aiActionExecuted = true;
                    show("AI J普攻");
                }
                else { _aiActionExecuted = true; show("AI动作校验：J超出范围"); }
                return true;
            }
            if (attack == "kj")
            {
                if (actualX <= _kjRange && actualY <= Y_TOLERANCE)
                {
                    pressKJ(now);
                    _jCombo++;
                    _aiActionExecuted = true;
                    show("AI KJ远距普攻");
                }
                else { _aiActionExecuted = true; show("AI动作校验：KJ超出范围"); }
                return true;
            }
            if (attack == "skill")
            {
                var skillKey:int = pkSkillKey(int(action["skillSlot"]), now);
                if (skillKey > 0)
                {
                    pressAttack(skillKey, now);
                    _jCombo = 0;
                    _aiActionExecuted = true;
                    show("AI技能槽" + int(action["skillSlot"]));
                }
                else { _aiActionExecuted = true; show("AI动作校验：技能不可用"); }
                return true;
            }
            _aiActionExecuted = true;
            show("AI动作校验：未知操作");
            return true;
        }

        private function pkSkillKey(slot:int, now:int):int
        {
            if (slot < 1 || slot > 6) return 0;
            var fields:Array = ["gAttack_1Code","gAttack_2Code","gAttack_3Code",
                "gAttack_4Code","gAttack_5Code","gAttack_6Code"];
            var key:int = int(_kc[fields[slot - 1]]);
            if (key <= 0 || key == NORMAL_ATTACK || Number(_retry[key]) > now) return 0;
            var ids:* = _skill["getSkillArrByKeyCode"](key, false);
            if (!ids) return 0;
            for each (var id:int in ids)
            {
                var data:* = _gd["g_skillList"]["getSkill"](id);
                if (usable(data) && skillCanReach(data, _enemy))
                {
                    _chosenSkill = data;
                    _retry[key] = now + 600;
                    return key;
                }
            }
            return 0;
        }

        private function skillCanReach(skill:*, target:*):Boolean
        {
            if (!skill || !target || !_me) return false;
            try
            {
                var cls:* = def("control.skill.SkillHitTestControl");
                var hitTest:* = cls ? cls["getInstance"]() : null;
                if (hitTest && hitTest["skillHitTest"](_me, target, skill)) return true;
            }
            catch (error:Error) { }
            var dx:Number = Math.abs(Number(target["x"]) - Number(_me["x"]));
            var dy:Number = Math.abs(Number(target["y"]) - Number(_me["y"]));
            var method:int = int(read(skill, "hitTestMethod", 0));
            if (method == 2)
            {
                var radius:Number = Number(read(skill, "rangeR", 0));
                return radius > 0 && dx * dx + dy * dy < radius * radius * 0.7;
            }
            if (method == 1)
            {
                var rangeX:Number = Math.abs(Number(read(skill, "x", 0))
                    + Number(read(skill, "rangeX", 0))) - 12;
                var rangeY:Number = Math.max(12,
                    Math.abs(Number(read(skill, "rangeY", 0)) / 2) - 5);
                return dx < rangeX && dy < rangeY;
            }
            return dx < 100 && dy < 30;
        }

        private function finishPKExperience(now:int):void
        {
            if (!_aiMode || !_aiProfileKey || _aiExperienceSent) return;
            _aiExperienceSent = true;
            var outcome:String = "unknown";
            var cvc:* = _cvc;
            try
            {
                if (!cvc)
                {
                    var cls:* = def("control.compete.CompeteViewControl");
                    if (cls) cvc = cls["getInstance"]();
                }
                var winner:int = cvc ? int(cvc["winerId"]) : 0;
                if (winner > 0 && _me && winner == int(_me["id"])) outcome = "win";
                else if (winner > 0) outcome = "loss";
            }
            catch (error:Error) { }
            var payload:Object = {
                kind:"pk",action:"finish",requestId:_aiMatchKey + "-finish",
                profileKey:_aiProfileKey,matchKey:_aiMatchKey,outcome:outcome,
                summary:"round=" + _matchCount + ";ai=" + _aiMode + ";track=" + _trackEnemy
                    + ";actions=" + _aiActionHistory.length,
                actions:_aiActionHistory
            };
            try
            {
                if (ExternalInterface.available)
                    ExternalInterface.call("mytPKAIRequest", String(payload.requestId), JsonCompat.pack(payload));
            }
            catch (error2:Error) { }
            if (_log != null) _log("[PK AI] match experience submitted outcome=" + outcome
                + " actions=" + _aiActionHistory.length);
        }

        private function nearestEnemy():*
        {
            var best:* = null;
            var distance:Number = Number.MAX_VALUE;
            for each (var player:* in _pm["m_playerList"]["values"])
            {
                if (player === _me || dead(player) || int(player["social"]) == int(_me["social"]) ||
                    int(player["mapID"]) != _map) continue;
                var dx:Number = Number(player["x"]) - Number(_me["x"]);
                var dy:Number = Number(player["y"]) - Number(_me["y"]);
                var len:Number = dx * dx + dy * dy;
                if (len < distance) { best = player; distance = len; }
            }
            return best;
        }

        private function readAttackPosition():void
        {
            _distance = DEFAULT_DISTANCE;
            _yOffset = 0;
            var ids:* = _skill["getSkillArrByKeyCode"](NORMAL_ATTACK, false);
            if (!ids) ids = _skill["getSkillArrByKeyCode"](int(_kc["gAttack_Code"]), false);
            if (!ids) return;
            for each (var id:int in ids)
            {
                var data:* = _gd["g_skillList"]["getSkill"](id);
                if (!data || int(data["hitTestMethod"]) != 1 || Number(data["rangeX"]) <= 0) continue;
                _distance = Math.max(18, Number(data["x"]) + Number(data["rangeX"]) / 2);
                _yOffset = Number(data["y"]) + Number(data["rangeY"]) / 2;
                break;
            }
        }

        private function readySkillKey(now:int):int
        {
            _chosenSkill = null;
            var fields:Array = ["gAttack_1Code", "gAttack_2Code", "gAttack_3Code", "gAttack_4Code", "gAttack_5Code", "gAttack_6Code"];
            var order:Array = [];
            var n:int;
            if (_aiMode)
            {
                for each (var priority:int in _pkSkillPriority)
                    if (priority >= 1 && priority <= 6 && order.indexOf(priority) < 0) order.push(priority);
            }
            for (n = 0; n < fields.length; n++)
            {
                var fallbackSlot:int = ((_skillCursor + n) % fields.length) + 1;
                if (order.indexOf(fallbackSlot) < 0) order.push(fallbackSlot);
            }
            for (n = 0; n < order.length; n++)
            {
                var index:int = int(order[n]) - 1;
                var key:int = int(_kc[fields[index]]);
                if (key <= 0 || key == NORMAL_ATTACK || key == int(_kc["gAttack_Code"]) || Number(_retry[key]) > now) continue;
                var ids:* = _skill["getSkillArrByKeyCode"](key, false);
                if (!ids) continue;
                for each (var id:int in ids)
                {
                    var data:* = _gd["g_skillList"]["getSkill"](id);
                    if (usable(data))
                    {
                        _chosenSkill = data;
                        _skillCursor = (index + 1) % fields.length;
                        return key;
                    }
                }
            }
            return 0;
        }

        private function hasConfiguredSkill(slot:int):Boolean
        {
            if (slot < 1 || slot > 6) return false;
            var fields:Array = ["gAttack_1Code", "gAttack_2Code", "gAttack_3Code",
                "gAttack_4Code", "gAttack_5Code", "gAttack_6Code"];
            var key:int = int(_kc[fields[slot - 1]]);
            if (key <= 0 || key == NORMAL_ATTACK || key == int(_kc["gAttack_Code"])) return false;
            var ids:* = _skill["getSkillArrByKeyCode"](key, false);
            if (!ids) return false;
            for each (var id:int in ids)
            {
                var data:* = _gd["g_skillList"]["getSkill"](id);
                if (data && Boolean(read(data, "castByKey", false))) return true;
            }
            return false;
        }

        private function usable(data:*):Boolean
        {
            if (!data || !Boolean(data["castByKey"]) || Number(data["coolTime"]) > 0) return false;
            var action:int = int(read(_me, "buffActId", 0));
            if (!action) action = int(_me["actID"]);
            var forbidden:* = read(data, "forbidenAction", null);
            if (forbidden && forbidden.indexOf(int(_me["actID"])) >= 0) return false;
            var previous:* = read(data, "prevAction", null);
            if (previous && previous.length && previous.indexOf(action) < 0)
            {
                var skills:* = read(data, "prevSkill", null);
                if (previous.indexOf(0) < 0 || !skills || skills.indexOf(int(_me["curSkillID"])) < 0) return false;
            }
            if (Boolean(read(data, "onlyUseInNormal", false)) && int(_me["buffSoulId"]) > 0) return false;
            if (Boolean(read(data, "onlyUseInShapeChanged", false)) && int(_me["buffSoulId"]) == 0) return false;
            var buffs:* = read(data, "buffCheck", null);
            if (buffs && buffs.length && !_skill["releaseCheckBuff"](data)) return false;
            var cost:Number = Number(data["consumeMP"]);
            if (cost <= 0) return true;
            var resource:String = "MP";
            var type:int = int(data["consumeType"]);
            if (type == 1) resource = "iCurAMP";
            else if (type == 3) resource = "curCMP";
            else if (type == 5) resource = "iCurSPV";
            else if (type == 8) resource = "curEMP";
            else if (type == 9) resource = "curGMP";
            else if (type == 7) { resource = "HP"; cost = Math.ceil(cost / 10000 * Number(_me["maxHP"])); }
            var container:* = read(_me, "buffContainer", null);
            var less:* = container ? read(container, "skillLessCost", null) : null;
            var multiplier:* = less ? less[type == 1 ? 2 : 0] : null;
            if ((resource == "MP" || type == 1) && multiplier != null) cost = Math.ceil(cost * Number(multiplier));
            return Number(read(_me, resource, 0)) >= cost;
        }

        private function setMove(key:int):void
        {
            if (_moveKey == key) return;
            if (_moveKey) release(_moveKey);
            _moveKey = 0;
            if (key > 0 && !_kc["state"][key])
            {
                _moveKey = key;
                _kc["doKeyDown"](key);
                _move["key4DirectionMovePlayer"](key);
            }
        }

        private function pressAttack(key:int, now:int):void
        {
            if (_kc["state"][key]) return;
            var hold:int = 100;
            if (key != NORMAL_ATTACK && _chosenSkill && int(_chosenSkill["type"]) == 4)
            {
                var delay:int = int(_chosenSkill["hitDelay"]);
                hold = delay >= 500 ? Math.max(800, Math.min(4500, delay + 150)) : 3100;
            }
            _attackKey = key;
            _attackKeys = [key];
            _attackReleaseAt = now + hold;
            _nextAttackAt = _attackReleaseAt + 130;
            _kc["doKeyDown"](key);
        }

        // Jump+J (KJ) reaches beyond the ordinary J hit range; keep both
        // virtual keys held briefly and always release them together.
        private function pressKJ(now:int):void
        {
            var jump:int = int(_kc["gJump_Code"]);
            var j:int = NORMAL_ATTACK;
            if (jump <= 0 || _kc["state"][jump] || _kc["state"][j]) return;
            _attackKeys = [];
            _kc["doKeyDown"](jump); _attackKeys.push(jump);
            _kc["doKeyDown"](j); _attackKeys.push(j);
            _attackKey = j;
            _attackReleaseAt = now + 160;
            _nextAttackAt = _attackReleaseAt + 160;
        }

        private function releaseAttack():void
        {
            if (_attackKeys && _attackKeys.length)
            {
                for each (var key:int in _attackKeys) release(key);
            }
            else if (_attackKey) release(_attackKey);
            _attackKeys = [];
            _attackKey = 0;
        }

        private function release(key:int):void
        {
            try { _kc["doKeyUp"](key); } catch (error:Error) { }
            try { _kc["state"][key] = false; } catch (error2:Error) { }
        }

        private function releaseKeys():void
        {
            setMove(0);
            releaseAttack();
            _turnUntil = 0;
        }

        private function clearTarget():void
        {
            releaseKeys();
            _me = _enemy = null;
            _retry = {};
            _jCombo = 0;
        }

        private function dead(player:*):Boolean { return Boolean(player["isDead"]) || Number(player["HP"]) <= 0; }

        // 隐藏“点击这里 返回神将世界哦！！”引导遮罩；同时兜底关闭结算面板
        private function killGuideOverlay(now:int):void
        {
            if (now < _guideScanAt) return;
            _guideScanAt = now + 700;
            _evalFound = false;
            try { scanGuide(_stage, 0); }
            catch (error:Error) { }
            if (_evalFound)
            {
                if (!_evalSince) _evalSince = now;
                else if (now - _evalSince > 1500)
                {
                    _evalSince = 0;
                    closeEvaluatePanel();
                    scheduleLeave(now, 2500);
                }
            }
            else
            {
                _evalSince = 0;
            }
        }

        private function scanGuide(node:DisplayObject, depth:int):Boolean
        {
            if (depth > 12) return false;
            if (!_evalFound && node && getQualifiedClassName(node) == "ui.compete::CompeteEvaluatePanel")
                _evalFound = true;
            if (node is TextField)
            {
                var tf:TextField = node as TextField;
                var txt:String = tf.text;
                if (txt && (txt.indexOf("返回神将世界") >= 0 || txt.indexOf("神将世界哦") >= 0))
                {
                    // 向上最多 3 层、且每层子节点不多的容器，避免误关整个界面层。
                    var target:DisplayObject = node;
                    var steps:int = 0;
                    while (steps < 3)
                    {
                        var p:DisplayObjectContainer = target.parent as DisplayObjectContainer;
                        if (!p || p == _stage || p.numChildren > 4) break;
                        target = p;
                        steps++;
                    }
                    if (target.visible && target.parent != null)
                    {
                        target.visible = false;
                        status("已隐藏引导遮罩");
                    }
                    return false;
                }
            }
            var c:DisplayObjectContainer = node as DisplayObjectContainer;
            if (c)
            {
                for (var i:int = 0; i < c.numChildren; i++)
                {
                    if (scanGuide(c.getChildAt(i), depth + 1)) return true;
                }
            }
            return false;
        }

        public function stop(message:String):void
        {
            _on = false;
            _aiRequestPending = false;
            _aiRequestId = "";
            _aiRequestKind = "";
            _aiLastAction = null;
            clearTarget();
            if (_tick >= 0) { clearInterval(_tick); _tick = -1; }
            status(message);
        }

        // 鼠标点到别的窗口/底部菜单时 Flash 失焦：游戏自己会 KeyControl.clearKeys() 松开所有键、
        // 停下角色并盖上“暂停”遮罩，但 KeyControl.doKeyDown 与技能释放并不检查焦点，所以
        // PK 照常可打。这里不再停止脚本，只把本地记录的按住状态清掉，下一拍重新按下。
        private function onDeactivate(event:Event):void
        {
            if (!_on) return;
            _moveKey = 0;
            _attackKey = 0;
            _attackKeys = [];
            _turnUntil = 0;
            _nextAttackAt = 0;
            _deactivated = true;
            if (_log != null) _log("[F6校场] 窗口失焦，PK继续运行（已重置按键状态）");
        }

        private function onActivate(event:Event):void { _deactivated = false; }

        // 失焦期间游戏的“暂停”遮罩会挡住画面，PK 运行时把它收起来。
        private function closeDeactivePanel():void
        {
            try
            {
                var cls:* = def("control.DeactiveControl");
                var panel:* = cls ? cls["getDeactivePanel"]() : null;
                if (panel && Boolean(panel["isOpen"]())) panel["closeDeactivePan"]();
            }
            catch (error:Error) { }
        }

        private function show(message:String):void
        {
            _message = message;
            if (getTimer() >= _renderAt) { notifyStatus(); _renderAt = getTimer() + 250; }
            // 战斗中的高频状态最多 5 秒打一条，足够排查问题又不刷屏
            if (_log != null && getTimer() - _showLogAt > 5000)
            {
                _showLogAt = getTimer();
                _log("[F6校场] " + message + (enemyId() >= 0 ? "　目标=" + enemyId() : "")
                    + "　已开" + _matchCount + "场");
            }
        }

        private function enemyId():int
        {
            return _enemy ? int(read(_enemy, "id", -1)) : -1;
        }

        private function status(message:String):void
        {
            _message = message;
            notifyStatus();
            // 日志彻底移除：_log 是 Hook 的空 logLine 回调（不产生任何输出/网络请求），
            // 不再有 URLLoader POST /www_sjsj/myt/hook-log 的兜底分支。
            if (_log != null)
            {
                _log("[F6校场] " + message + "　已开" + _matchCount + "场");
            }
        }

        private function notifyStatus():void
        {
            if (_statusChanged != null) _statusChanged();
        }

        private function read(object:*, key:String, fallback:*):*
        {
            try { var value:* = object[key]; return value === undefined ? fallback : value; }
            catch (error:Error) { return fallback; }
        }

        private function def(name:String):*
        {
            try { return getDefinitionByName(name); } catch (error:Error) { return null; }
        }
    }
}
