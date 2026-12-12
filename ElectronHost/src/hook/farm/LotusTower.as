        // ===== 轮回莲台（正常挑战流程，不修改游戏伤害/怪物/生存逻辑） =====
        private static const LOTUS_MAX_FLOOR:int = 220;
        private static const LOTUS_I_FALLBACK:int = 73;  // 默认 I
        private static const LOTUS_L_FALLBACK:int = 76;  // 默认 L
        private static const LOTUS_F_FALLBACK:int = 70;  // 塔内临时技能1（默认 F）
        private static const LOTUS_SPACE_FALLBACK:int = 32;  // 塔内临时技能2（默认 空格）
        private static const LOTUS_OPEN_WAIT:int = 700;
        private static const LOTUS_ENTER_TIMEOUT:int = 30000;
        private static const LOTUS_RESULT_WAIT:int = 900;
        private static const LOTUS_DEATH_WAIT:int = 14000;

        private var _lotusOn:Boolean = false;
        private var _lotusTimer:int = -1;
        private var _lotusState:String = "未运行";
        private var _lotusStateSince:int = 0;
        private var _lotusFloor:int = 0;
        private var _lotusAttemptFloor:int = 0;
        private var _lotusFailures:int = 0;
        private var _lotusMapLayers:Object = {};
        private var _lotusMapList:Array = [];
        private var _lotusCastKey:int = 0;
        private var _lotusReleaseAt:int = 0;
        private var _lotusIUsed:Boolean = false;
        private var _lotusLUsed:Boolean = false;
        private var _lotusSlot:int = 0;
        private var _lotusSlotOrder:Array = [];
        private var _lotusNextSlot:int = 0;
        private var _lotusSwapAt:int = 0;
        private var _lotusSwapTries:int = 0;
        private var _lotusSwapDisabled:Boolean = false;
        private var _lotusSkipSkillAt:int = 0;
        private var _lotusDeathAt:int = 0;
        private var _lotusClearSince:int = 0;
        private var _lotusNeedAdvance:Boolean = false;
        private var _lotusResultAfterDeath:Boolean = false;
        private var _lotusResultRetries:int = 0;
        private var _lotusBossTrack:Object = null;
        private var _lotusMoveKeys:Array = [];
        private var _lotusDodge:BossDodge;
        private var _lotusLogAt:int = 0;

        private function lotusToggle():void
        {
            if (_lotusOn) { lotusStop("用户关闭"); return; }
            var gd:* = def("data.GameData");
            if (!gd || !gd["me"] || Number(gd["me"]["maxHP"]) <= 0)
            {
                logLine("[轮回莲台] 请先进入游戏");
                ExternalInterface.call("mytNotify", "请先进入游戏，再开始轮回莲台");
                return;
            }
            stopOtherScripts("lotus");
            _lotusOn = true;
            _lotusFailures = 0;
            _lotusAttemptFloor = 0;
            _lotusFloor = 0;
            _lotusNeedAdvance = false;
            _lotusDeathAt = 0;
            _lotusDodge = new BossDodge(def, logLine);
            _lotusBuildMapTable();
            // 在副本里启动时先确认是不是莲台：是则直接接手战斗，不是则拒绝，
            // 避免把莲台面板开到别的副本上（会改变副本内的换魂冷却/计时显示）。
            if (_lotusGameArea() == 2 && !_lotusInDungeon())
            {
                var why:String = "当前在其它副本中，请先回城再开始轮回莲台";
                logLine("[轮回莲台] " + why);
                ExternalInterface.call("mytNotify", why);
                return;
            }
            _lotusSetState("打开轮回莲台…");
            logLine("[轮回莲台] 开始挑战，连续失败上限=" + 10 + "，目标上限=" + LOTUS_MAX_FLOOR + "层");
            _lotusOpenTower();
            if (_lotusTimer < 0) _lotusTimer = setInterval(_lotusTick, 100);
            hudUpdate();
        }

        private function lotusStop(reason:String):void
        {
            _lotusOn = false;
            if (_lotusTimer >= 0) { clearInterval(_lotusTimer); _lotusTimer = -1; }
            _lotusReleaseKeys();
            if (_lotusDodge) _lotusDodge.reset();
            _lotusDodge = null;
            _lotusSetState("已停止：" + reason);
            logLine("[轮回莲台] 停止：" + reason + "；当前层=" + _lotusFloor + " 连续失败=" + _lotusFailures);
            hudUpdate();
        }

        private function _lotusSetState(s:String):void
        {
            _lotusState = s;
            _lotusStateSince = getTimer();
        }

        private function _lotusTower():*
        {
            var cls:* = def("newFunc.thousandTower.ThousandTowerControl");
            return cls ? cls["getInstance"]() : null;
        }

        private function _lotusBuildMapTable():void
        {
            _lotusMapLayers = {};
            _lotusMapList = [];
            var tc:* = _lotusTower();
            if (!tc) return;
            try
            {
                // 先确保赛季楼层表已初始化（只读 XML，不打开面板）。
                tc["initThousandTowerData"]();
            }
            catch (ignored:Error) { }
            try
            {
                for (var f:int = 1; f <= LOTUS_MAX_FLOOR; f++)
                {
                    var row:* = tc["getThousandTowerData"](f);
                    if (!row) continue;
                    var ids:Array = [];
                    var idNames:Array = ["ID", "SceneID", "MapID", "SceneId", "MapId"];
                    for each (var n:String in idNames)
                    {
                        if (n in row && int(row[n]) > 0 && ids.indexOf(int(row[n])) < 0) ids.push(int(row[n]));
                    }
                    for each (var mapId:int in ids)
                    {
                        _lotusMapLayers[String(mapId)] = f;
                        if (_lotusMapList.indexOf(mapId) < 0) _lotusMapList.push(mapId);
                    }
                }
            }
            catch (ignored:Error) { }
        }

        private function _lotusMapLayer(mapId:int):int
        {
            if (_lotusMapLayers[String(mapId)] != null) return int(_lotusMapLayers[String(mapId)]);
            // 不再用 601xx 顺序号猜：60101~60170 是旧试炼塔，60101~60140 是爬塔，
            // 猜错会把别的副本当成轮回莲台。楼层表只认 propTowerScenes 的 ID。
            return 0;
        }

        private function _lotusOpenTower():void
        {
            var tc:* = _lotusTower();
            if (!tc) { lotusStop("游戏版本没有轮回莲台控制器"); return; }
            try
            {
                tc["openThousandTower"]();
                // 上一轮可能被 showThousandTowerPanel(false) 隐藏；面板仍在才是合法挑战入口。
                try { tc["showThousandTowerPanel"](true); } catch (ignored:Error) { }
                _lotusBuildMapTable();
                if (_lotusInDungeon())
                {
                    // 已经在莲台副本里：收起面板，直接接手当前层战斗。
                    try { tc["showThousandTowerPanel"](false); } catch (ignored:Error) { }
                    _lotusFightStarted(_lotusCurrLayer(tc));
                    return;
                }
                _lotusSetState("读取楼层数据…");
            }
            catch (err:Error) { lotusStop("打开轮回莲台失败：" + err.message); }
        }

        private function _lotusGameArea():int
        {
            try
            {
                var cfg:* = def("cfg.staticCFG");
                if (cfg) return int(cfg["GameArea"]);
            }
            catch (ignored:Error) { }
            return 0;
        }

        // 是否正在轮回莲台副本里（而非城市/面板）。
        // 面板在进本后仍保持 popup（只是隐藏/visible=false），普通副本不会打开它，
        // 结合 GameArea==2（实例内）即可判定，不依赖 601xx 或场景 ID 的猜测。
        private function _lotusInDungeon():Boolean
        {
            var ok:Boolean = false;
            try
            {
                var tc:* = _lotusTower();
                if (tc && tc["checkThousandTowerIsPop"] && Boolean(tc["checkThousandTowerIsPop"]()))
                    ok = (_lotusGameArea() == 2);
            }
            catch (ignored:Error) { ok = false; }
            return ok;
        }

        // 当前层数以服务端 30612 刷回的 currLayer 为准；读不到就沿用已知楼层。
        private function _lotusCurrLayer(tc:*):int
        {
            var l:int = tc ? int(tc["currLayer"]) : 0;
            return l > 0 ? l : _lotusFloor;
        }

        private function _lotusEnter():void
        {
            var tc:* = _lotusTower();
            if (!tc) { lotusStop("轮回莲台控制器不可用"); return; }
            var layer:int = int(tc["currLayer"]);
            if (layer <= 0) layer = 1;
            _lotusFloor = layer;
            if (layer > LOTUS_MAX_FLOOR) { lotusStop("已完成第" + LOTUS_MAX_FLOOR + "层"); return; }
            if (!tc["getThousandTowerData"](layer))
            {
                if (getTimer() - _lotusStateSince < 8000) return;
                lotusStop("第" + layer + "层配置未加载（本地赛季数据与220层版本不匹配）");
                return;
            }
            _lotusAttemptFloor = layer;
            _lotusResetSoulCycle();
            if (!_lotusLineupOk(layer))
            {
                lotusStop("第" + layer + "层阵容不满足进入条件（国籍/武器数量限制）");
                return;
            }
            _lotusSetState("进入第" + layer + "层…");
            logLine("[轮回莲台] 请求挑战第" + layer + "层");
            try
            {
                // 使用游戏公开的挑战入口；服务端仍校验阵容、层数和挑战状态。
                // 面板语义（ThousandTowerPanel）："开始挑战" isCurrLayer=0 → 进入当前/下一层；
                // "挑战上一层" isCurrLayer=1 → 重打上一层。自动刷层必须用 0（开始挑战），
                // 用 1 会去重打已通关的上一层，导致层数不推进。
                tc["isCurrLayer"] = 0;
                tc["requestEnterLayer"]();
            }
            catch (err:Error)
            {
                _lotusAttemptFailed("进入挑战异常：" + err.message);
            }
        }

        private function _lotusTick():void
        {
            if (!_lotusOn) return;
            try
            {
                var gd:* = def("data.GameData");
                var me:* = gd ? gd["me"] : null;
                var mapId:int = me ? int(me["mapID"]) : 0;
                var mapLayer:int = _lotusMapLayer(mapId);
                var now:int = getTimer();
                var tc:* = _lotusTower();

                if (_lotusState == "读取楼层数据…")
                {
                    if (_lotusInDungeon()) { _lotusFightStarted(_lotusCurrLayer(tc)); return; }
                    if (now - _lotusStateSince >= LOTUS_OPEN_WAIT)
                    {
                        // 楼层表来自 propTowerScenes；表为空时先重读，仍为空就停，避免误判其它副本。
                        if (_lotusMapList.length == 0) _lotusBuildMapTable();
                        if (_lotusMapList.length == 0)
                        {
                            if (now - _lotusStateSince >= LOTUS_OPEN_WAIT + 8000)
                                lotusStop("本地没有轮回莲台楼层配置(propTowerScenes)，无法识别副本地图");
                            return;
                        }
                        // 30611/30612 是异步的：currLayer 还没刷回来就进本会打错层。
                        var layer:int = tc ? int(tc["currLayer"]) : 0;
                        // 上一层通关后，要等服务端把 currLayer 抬到新层（> _lotusFloor）
                        // 再进，否则会重复挑战已通关的层。失败重试则不需要抬层。
                        if (_lotusNeedAdvance && layer > 0 && layer <= _lotusFloor
                            && now - _lotusStateSince < LOTUS_OPEN_WAIT + 10000) return;
                        if ((layer <= 0 || !tc["getThousandTowerData"](layer))
                            && now - _lotusStateSince < LOTUS_OPEN_WAIT + 10000) return;
                        _lotusEnter();
                    }
                    return;
                }
                if (_lotusState.indexOf("进入第") == 0)
                {
                    if (_lotusInDungeon()) { _lotusFightStarted(_lotusCurrLayer(tc)); return; }
                    if (now - _lotusStateSince >= LOTUS_ENTER_TIMEOUT)
                        _lotusAttemptFailed("进入第" + _lotusAttemptFloor + "层超时");
                    return;
                }
                if (_lotusState == "战斗中")
                {
                    if (_lotusInDungeon())
                    {
                        var curLayer:int = _lotusCurrLayer(tc);
                        if (curLayer > _lotusAttemptFloor)
                        {
                            _lotusAttemptFloor = curLayer;
                            _lotusFloor = curLayer;
                            _lotusFailures = 0;
                            _lotusResetSoulCycle();
                            _lotusSetState("战斗中");
                            logLine("[轮回莲台] 推进至第" + curLayer + "层；连续失败计数清零");
                        }
                        if (!me || Number(me["HP"]) <= 0)
                        {
                            _lotusReleaseKeys();
                            if (_lotusDeathAt == 0) _lotusDeathAt = now;
                            if (now - _lotusDeathAt >= LOTUS_DEATH_WAIT)
                            {
                                _lotusLeaveAfterDeath();
                                _lotusSetState("等待失败结算…");
                            }
                            return;
                        }
                        _lotusDeathAt = 0;
                        _lotusFightTick(now, gd, me);
                        return;
                    }
                    // 离开莲台地图：胜负结果待服务端数据确认。
                    _lotusReleaseKeys();
                    _lotusSetState("等待结果确认…");
                    return;
                }
                if (_lotusState == "等待失败结算…")
                {
                    if (_lotusInDungeon())
                    {
                        if (me && Number(me["HP"]) > 0) _lotusFightStarted(_lotusCurrLayer(tc));
                        else if (now - _lotusStateSince >= 15000)
                            lotusStop("死亡后仍停留在副本，未能安全返回挑战界面");
                        return;
                    }
                    if (_lotusGameArea() == 2 && now - _lotusStateSince < 20000) return;
                    _lotusConfirmResult(false);
                    return;
                }
                if (_lotusState == "等待结果确认…")
                {
                    // 等客户端真正离开副本（GameArea 不再是 2）再拉数据，
                    // 否则 30612 还没结算，currLayer 不变会被误判成失败。
                    if (_lotusGameArea() == 2 && now - _lotusStateSince < 20000) return;
                    if (now - _lotusStateSince >= LOTUS_RESULT_WAIT) _lotusConfirmResult(true);
                    return;
                }
                if (_lotusState == "读取结果数据…")
                {
                    if (now - _lotusStateSince >= 900) _lotusApplyResult();
                    return;
                }
                if (_lotusState.indexOf("准备下一层…") == 0)
                {
                    if (now - _lotusStateSince >= LOTUS_OPEN_WAIT) _lotusOpenTower();
                    return;
                }
            }
            catch (err:Error)
            {
                _lotusReleaseKeys();
                logLine("[轮回莲台] tick异常：" + err.message);
                lotusStop("运行异常");
            }
        }

        private function _lotusFightStarted(layer:int):void
        {
            // 进本后把面板收起来（只改 visible，isPopUp 保持 true，
            // checkThousandTowerIsPop 仍为 true，_lotusInDungeon 判定不受影响），
            // 避免面板盖住战斗画面。
            try
            {
                var tc:* = _lotusTower();
                if (tc) tc["showThousandTowerPanel"](false);
            }
            catch (ignored:Error) { }
            _lotusFloor = layer;
            if (_lotusAttemptFloor <= 0) _lotusAttemptFloor = layer;
            if (layer > _lotusAttemptFloor)
            {
                _lotusAttemptFloor = layer;
                _lotusFailures = 0;
            }
            _lotusDeathAt = 0;
            _lotusClearSince = 0;
            _lotusNeedAdvance = false;
            _lotusResetSoulCycle();
            _lotusSwapDisabled = !_lotusCanSwapSoul();
            _lotusSetState("战斗中");
            logLine("[轮回莲台] 进入第" + layer + "层，启动Boss预判闪避与四武魂I/L轮换"
                + (_lotusSwapDisabled ? "；本层规则不允许换武魂，只用当前武魂" : ""));
        }

        private function _lotusConfirmResult(allowAdvance:Boolean):void
        {
            var tc:* = _lotusTower();
            if (!tc) { lotusStop("轮回莲台控制器丢失"); return; }
            _lotusResultAfterDeath = !allowAdvance;
            _lotusResultRetries = 0;
            _lotusRequestData();
            _lotusSetState("读取结果数据…");
        }

        // 30611 → 30612 回调刷新 currLayer。发送入口在 ThousandTowerSend（静态），
        // 控制器本身没有 requestThousandTowerData 方法。
        private function _lotusRequestData():void
        {
            try
            {
                var send:* = def("newFunc.thousandTower.ThousandTowerSend");
                if (send && send["requestThousandTowerData"]) send["requestThousandTowerData"]();
            }
            catch (ignored:Error) { }
        }

        private function _lotusApplyResult():void
        {
            var tc:* = _lotusTower();
            if (!tc) { lotusStop("轮回莲台控制器丢失"); return; }
            var layer:int = int(tc["currLayer"]);
            if (!_lotusResultAfterDeath && layer <= _lotusAttemptFloor && _lotusResultRetries < 4)
            {
                _lotusResultRetries++;
                _lotusRequestData();
                _lotusSetState("读取结果数据…");
                return;
            }
            if (!_lotusResultAfterDeath && layer > _lotusAttemptFloor)
            {
                _lotusFloor = layer;
                _lotusFailures = 0;
                _lotusNeedAdvance = true;
                if (layer > LOTUS_MAX_FLOOR) { lotusStop("已完成第" + LOTUS_MAX_FLOOR + "层"); return; }
                logLine("[轮回莲台] 第" + _lotusAttemptFloor + "层成功；继续第" + layer + "层");
            }
            else
            {
                _lotusFailures++;
                _lotusNeedAdvance = false;
                logLine("[轮回莲台] 第" + _lotusAttemptFloor + "层失败（连续" + _lotusFailures + "/10）");
                if (_lotusFailures >= 10) { lotusStop("连续失败10次"); return; }
            }
            _lotusAttemptFloor = 0;
            _lotusSetState("准备下一层…");
        }

        private function _lotusAttemptFailed(reason:String):void
        {
            _lotusReleaseKeys();
            _lotusFailures++;
            logLine("[轮回莲台] " + reason + "（连续失败" + _lotusFailures + "/10）");
            if (_lotusFailures >= 10) { lotusStop("连续失败10次"); return; }
            _lotusAttemptFloor = 0;
            _lotusSetState("准备下一层…");
        }

        private function _lotusLeaveAfterDeath():void
        {
            // 等游戏正常的一次复活/失败倒计时处理；仍停留且死亡才调用客户端正常离开接口。
            try
            {
                var send:* = def("net.protocol.map.Send");
                if (send) send["leaveInstance"]();
            }
            catch (err:Error) { logLine("[轮回莲台] 离开失败地图异常：" + err.message); }
        }

        private function _lotusResetSoulCycle():void
        {
            _lotusReleaseKeys();
            _lotusIUsed = false;
            _lotusLUsed = false;
            _lotusSlotOrder = [];
            var soulModel:* = def("data.soul.SoulModel");
            var model:* = soulModel ? soulModel["getInstance"]() : null;
            for (var i:int = 1; i <= 4; i++)
            {
                try
                {
                    var soul:* = model ? model["getSoul"](i) : null;
                    if (soul && soul["ball"]) _lotusSlotOrder.push(i);
                }
                catch (ignored:Error) { }
            }
            _lotusSlot = 0;
            _lotusNextSlot = 0;
            _lotusSwapAt = 0;
            _lotusSwapTries = 0;
            _lotusSkipSkillAt = getTimer() + 9000;
            // 轮回莲台每层重新进本时，游戏都会把出战重置为第 1 个武魂（面板"出战"在槽1）。
            // 显式从槽1开始 I/L 轮换；读 slotID 可能是上一层的旧槽位（场景还没切完），
            // 会从错误的武魂开始放技能。槽1没有武魂才回退到当前 slotID。
            if (_lotusSlotOrder.indexOf(1) >= 0)
            {
                _lotusSlot = 1;
            }
            else
            {
                var gd:* = def("data.GameData");
                if (gd && gd["me"]) _lotusSlot = int(gd["me"]["slotID"]);
            }
        }

        private function _lotusFightTick(now:int, gd:*, me:*):void
        {
            var kc:* = def("control.KeyControl");
            var skillControl:* = def("control.player.me.SkillMeActControl");
            var sc:* = skillControl ? skillControl["getInstance"]() : null;
            if (!kc || !sc) return;

            var targets:Array = BattleTargets.collect(def, me, true);
            var boss:Object = BattleTargets.nearestBoss(targets);
            var target:Object = boss ? boss : BattleTargets.nearest(targets, me);
            if (!boss) _lotusBossTrack = null;

            // 1) 躲避优先：Boss 地面危险区 > Boss 主动追踪。躲避期间仍然放 I/L。
            var danger:Object = _lotusDodge ? _lotusDodge.escapeTarget(now, me) : null;
            if (danger == null && boss && _lotusBossIsChasing(boss, me, now))
                danger = _lotusEscapePoint(me, boss);
            if (danger != null)
            {
                _lotusMoveTo(kc, me, Number(danger["x"]), Number(danger["y"]));
                _lotusReleaseExpired(kc, now);
                if (_lotusCastKey <= 0 && target != null)
                {
                    if (!_lotusTryCast(now, gd, me, sc, kc, target)
                        && _lotusIUsed && _lotusLUsed) _lotusSwapSoul(now, gd, me);
                }
                _lotusLogStatus(now, "躲避追踪/危险区");
                return;
            }

            // 2) 屏内没有可打目标：房间已清空就等结算；还有怪就走传送门继续找。
            if (target == null)
            {
                _lotusReleaseExpired(kc, now);
                var cleared:Boolean = _lotusRoomCleared();
                if (!cleared)
                {
                    _lotusClearSince = 0;
                    var portal:Object = _lotusPortal(me);
                    if (portal != null)
                    {
                        _lotusMoveTo(kc, me, Number(portal["x"]), Number(portal["y"]), 30, 24);
                        _lotusLogStatus(now, "前往下一区域");
                        return;
                    }
                }
                _lotusMoveTo(kc, me, Number(me["x"]), Number(me["y"]));
                // 轮回莲台每层只有一个 Boss：Boss 死后游戏不会自动进下一层，
                // 要由玩家点左上角"退出副本"回面板再点"开始挑战"。这里在确认
                // 房间已清空后等 3 秒（让死亡/结算注册）就走正常离本接口，
                // 回城后由结果分支推进并重新开始挑战下一层。
                // 未清空但也没有传送门（Boss 未刷出/卡住）时放宽到 25 秒兜底离本。
                if (_lotusClearSince == 0) _lotusClearSince = now;
                else if (now - _lotusClearSince >= (cleared ? 3000 : 25000))
                {
                    _lotusClearSince = 0;
                    _lotusReleaseKeys();
                    _lotusLeaveAfterDeath();
                    _lotusSetState("等待结果确认…");
                    logLine("[轮回莲台] " + (cleared ? "Boss已击杀，离本回面板准备挑战下一层"
                        : "长时间无可打目标，离本兜底"));
                    return;
                }
                _lotusLogStatus(now, cleared ? "等待结算" : "等待结算/敌人出现");
                return;
            }
            _lotusClearSince = 0;

            // 3) 接近目标后再出手：I/L 多为近身判定，距离太远只赶路。
            var ddx:Number = Number(target.x) - Number(me["x"]);
            var ddy:Number = Number(target.y) - Number(me["y"]);
            if (Math.abs(ddx) > 120 || Math.abs(ddy) > 70)
            {
                _lotusMoveTo(kc, me, Number(target.x), Number(target.y), 90, 60);
                _lotusReleaseExpired(kc, now);
                _lotusLogStatus(now, "接近" + (boss ? "Boss" : "目标"));
                return;
            }

            _lotusMoveTo(kc, me, Number(me["x"]), Number(me["y"]));
            _lotusReleaseExpired(kc, now);
            if (_lotusCastKey > 0) return;
            if (_lotusTryCast(now, gd, me, sc, kc, target)) return;
            if (_lotusIUsed && _lotusLUsed) _lotusSwapSoul(now, gd, me);
            _lotusLogStatus(now, "等待技能就绪");
        }

        // 当前武魂按 I → L 顺序出手；两个都处理完返回 false（由调用方换武魂）。
        private function _lotusTryCast(now:int, gd:*, me:*, sc:*, kc:*, target:Object):Boolean
        {
            if (_lotusSlot == 0) _lotusSlot = int(me["slotID"]);
            var iKey:int = int(kc["gAttack_2Code"]) > 0 ? int(kc["gAttack_2Code"]) : LOTUS_I_FALLBACK;
            var lKey:int = int(kc["gAttack_4Code"]) > 0 ? int(kc["gAttack_4Code"]) : LOTUS_L_FALLBACK;
            if (!_lotusIUsed)
            {
                var iSkill:* = DailyCombatRules.readySkillByCode(sc, gd, me, iKey);
                if (iSkill) { _lotusCast(kc, iKey, iSkill, now, "I"); _lotusIUsed = true; return true; }
                if (now >= _lotusSkipSkillAt)
                {
                    _lotusIUsed = true;
                    logLine("[轮回莲台] 槽" + _lotusSlot + " 的I技能暂不可用，先继续轮换");
                }
            }
            if (!_lotusLUsed)
            {
                var lSkill:* = DailyCombatRules.readySkillByCode(sc, gd, me, lKey);
                if (lSkill) { _lotusCast(kc, lKey, lSkill, now, "L"); _lotusLUsed = true; return true; }
                if (now >= _lotusSkipSkillAt)
                {
                    _lotusLUsed = true;
                    logLine("[轮回莲台] 槽" + _lotusSlot + " 的L技能暂不可用，先继续轮换");
                }
            }
            // 轮回莲台给的塔内临时技能（服务器 1333 推送，占用 F/空格 两个快捷格）：
            // 主代码 getSkillArrByKeyCode 在塔里让 F=temp[0]、空格=temp[1]。这是塔的
            // 高伤技能池，I/L 转完顺手按一下，CD 由游戏侧管理，按了就多一轮伤害。
            if (_lotusTempSkillAt(gd, 0))
            {
                var fKey:int = int(kc["gAttack_7Code"]) > 0 ? int(kc["gAttack_7Code"]) : LOTUS_F_FALLBACK;
                _lotusCast(kc, fKey, _lotusTempSkillAt(gd, 0), now, "F临时");
                return true;
            }
            if (_lotusTempSkillAt(gd, 1))
            {
                var sKey:int = int(kc["gAttack_8Code"]) > 0 ? int(kc["gAttack_8Code"]) : LOTUS_SPACE_FALLBACK;
                _lotusCast(kc, sKey, _lotusTempSkillAt(gd, 1), now, "空格临时");
                return true;
            }
            return false;
        }

        // 取塔内临时技能第 index 个（CD=0 才返回，否则 null）。temp[0]=F、temp[1]=空格。
        private function _lotusTempSkillAt(gd:*, index:int):*
        {
            try
            {
                if (!gd || !gd["g_tempSkillList"]) return null;
                var tsl:* = gd["g_tempSkillList"];
                if (!tsl["getValues"]) return null;
                var vals:* = tsl["getValues"]();
                if (!vals || vals.length <= index) return null;
                var s:* = vals[index];
                if (!s) return null;
                if (Number(s["coolTime"]) > 0) return null;
                return s;
            }
            catch (ignored:Error) { }
            return null;
        }

        // Boss 追踪时朝远离 Boss 的方向取走位点。
        private function _lotusEscapePoint(me:*, boss:Object):Object
        {
            var awayX:Number = Number(me["x"]) - Number(boss.x);
            var awayY:Number = Number(me["y"]) - Number(boss.y);
            var len:Number = Math.sqrt(awayX * awayX + awayY * awayY);
            if (len < 1) { awayX = 0; awayY = -1; len = 1; }
            return {x: Number(me["x"]) + awayX / len * 180, y: Number(me["y"]) + awayY / len * 120};
        }

        // 房间是否已清空（游戏口径：HitTestCampManage.isShowTransport）。
        private function _lotusRoomCleared():Boolean
        {
            try
            {
                var cls:* = def("control.player.RoleMonsterControl");
                var rc:* = cls ? cls["getInstance"]() : null;
                if (rc && rc["allMonsterBeKilled"]) return Boolean(rc["allMonsterBeKilled"]());
            }
            catch (ignored:Error) { }
            return false;
        }

        // 屏内没怪但房间没清空：走向最近的可见传送门继续找怪。
        private function _lotusPortal(me:*):Object
        {
            try
            {
                var cls:* = def("control.map.MapTransportControl");
                var control:* = cls ? cls["getInstance"]() : null;
                if (!control || !control["enableSwitch"]) return null;
                var best:Object = null;
                var bestD:Number = Number.MAX_VALUE;
                var list:* = control["m_transportDatas"];
                if (!list) return null;
                for each (var td:* in list)
                {
                    if (!td) continue;
                    if (control["isTransportHide"] && control["isTransportHide"](int(td.id))) continue;
                    var d:Number = Math.abs(Number(td.x) - Number(me["x"]))
                        + Math.abs(Number(td.y) - Number(me["y"]));
                    if (d < bestD) { bestD = d; best = {id:int(td.id), x:Number(td.x), y:Number(td.y)}; }
                }
                return best;
            }
            catch (ignored:Error) { return null; }
            return null;
        }

        // 本层是否允许换武魂（PassControl.cachePassData.CanExchangeSoul；读不到就不预判）。
        private function _lotusCanSwapSoul():Boolean
        {
            try
            {
                var pc:* = def("control.pass.PassControl");
                var inst:* = pc ? pc["getInstance"]() : null;
                var pd:* = inst ? inst["cachePassData"] : null;
                if (pd && ("CanExchangeSoul" in pd)) return int(pd["CanExchangeSoul"]) == 1;
            }
            catch (ignored:Error) { }
            return true;
        }

        // 进本前按游戏面板同样的规则校验阵容（国籍/武器数量限制），
        // 避免服务端连续拒绝 10 次才停。
        private function _lotusLineupOk(layer:int):Boolean
        {
            try
            {
                var tc:* = _lotusTower();
                var row:* = tc ? tc["getThousandTowerData"](layer) : null;
                if (!row) return true;
                var smClass:* = def("data.soul.SoulModel");
                var sm:* = smClass ? smClass["getInstance"]() : null;
                if (!sm) return true;
                var box:* = sm["getAttrKeyBox"]();
                var byCountry:Object = {};
                var byWeapon:Object = {};
                for (var i:int = 1; i <= 4; i++)
                {
                    var soul:* = sm["getSoul"](i);
                    if (!soul || !soul["ball"]) continue;
                    var ax:* = box ? box["getValue"](soul["ball"]["itemId"]) : null;
                    if (!ax) continue;
                    var c:int = int(ax["country"]);
                    var w:int = int(ax["weaponType"]);
                    byCountry[c] = (byCountry[c] != null ? int(byCountry[c]) : 0) + 1;
                    byWeapon[w] = (byWeapon[w] != null ? int(byWeapon[w]) : 0) + 1;
                }
                if (!_lotusRuleOk(row["NoEnterRules"], byCountry)) return false;
                if (!_lotusRuleOk(row["LimitWeaponRule"], byWeapon)) return false;
            }
            catch (ignored:Error) { }
            return true;
        }

        // 规则格式与面板一致：[[类型, 上限], ...]；数量达到上限即不可进入。
        private function _lotusRuleOk(text:String, counts:Object):Boolean
        {
            if (text == null || text == "") return true;
            try
            {
                var util:* = def("utils.StringUtil");
                var arr:Array = util ? util["extractStringToNumberInArray"](text) : null;
                for (var i:int = 0; arr && i < arr.length; i++)
                {
                    var pair:Array = arr[i];
                    if (!pair || pair.length < 2) continue;
                    if (int(counts[int(pair[0])]) >= int(pair[1])) return false;
                }
            }
            catch (ignored:Error) { }
            return true;
        }

        private function _lotusBossIsChasing(boss:Object, me:*, now:int):Boolean
        {
            var role:* = boss ? boss.role : null;
            if (!role) { _lotusBossTrack = null; return false; }
            var id:int = int(role["id"]);
            var bx:Number = Number(role["x"]), by:Number = Number(role["y"]);
            var dx:Number = Number(me["x"]) - bx, dy:Number = Number(me["y"]) - by;
            var dist:Number = Math.sqrt(dx * dx + dy * dy);
            var prev:Object = _lotusBossTrack;
            var chasing:Boolean = false;
            if (prev && int(prev.id) == id && now > int(prev.at) && dist < 300)
            {
                var vx:Number = bx - Number(prev.x), vy:Number = by - Number(prev.y);
                var speed:Number = Math.sqrt(vx * vx + vy * vy);
                // 只在Boss自身正朝角色靠近时躲避，避免Boss只是靠近就无条件逃跑。
                chasing = speed >= 2 && (vx * dx + vy * dy) / (speed * Math.max(1, dist)) > 0.58;
            }
            _lotusBossTrack = {id:id, x:bx, y:by, at:now};
            return chasing;
        }

        private function _lotusCast(kc:*, key:int, skill:*, now:int, label:String):void
        {
            _lotusCastKey = key;
            var hold:int = DailyCombatRules.holdTime(skill);
            _lotusReleaseAt = hold < 0 ? now + 4000 : now + hold;
            kc["doKeyDown"](key);
            _lotusSkipSkillAt = now + 9000;
            logLine("[轮回莲台] 第" + _lotusAttemptFloor + "层 槽" + _lotusSlot + " 释放" + label
                + " " + skill["name"] + "（" + skill["id"] + "）");
        }

        private function _lotusReleaseExpired(kc:*, now:int):void
        {
            if (_lotusCastKey <= 0) return;
            var state:* = kc["state"];
            if ((state && !Boolean(state[_lotusCastKey])) || (_lotusReleaseAt > 0 && now >= _lotusReleaseAt))
                _lotusReleaseCast(kc);
        }

        private function _lotusReleaseCast(kc:* = null):void
        {
            if (_lotusCastKey <= 0) return;
            if (!kc) kc = def("control.KeyControl");
            try { if (kc) kc["doKeyUp"](_lotusCastKey); } catch (ignored:Error) { }
            _lotusCastKey = 0;
            _lotusReleaseAt = 0;
        }

        private function _lotusSwapSoul(now:int, gd:*, me:*):void
        {
            if (_lotusSwapDisabled || _lotusSlotOrder.length <= 1)
            {
                _lotusIUsed = false;
                _lotusLUsed = false;
                _lotusSkipSkillAt = now + 9000;
                return;
            }
            var change:* = def("func.changesoul.ChangeSoulControl");
            var ctrl:* = change ? change["getInstance"]() : null;
            if (!ctrl) return;
            if (_lotusSwapAt > 0)
            {
                var active:int = int(me["slotID"]);
                if (active == _lotusNextSlot)
                {
                    _lotusSlot = active;
                    _lotusIUsed = false;
                    _lotusLUsed = false;
                    _lotusSwapAt = 0;
                    _lotusSwapTries = 0;
                    _lotusSkipSkillAt = now + 9000;
                    logLine("[轮回莲台] 切换到备战席武魂槽" + active);
                    return;
                }
                if (now - _lotusSwapAt < 1800) return;
                _lotusSwapAt = now;
                _lotusSwapTries++;
                if (_lotusSwapTries >= 3)
                {
                    // 连续失败多半是本层规则/服务端不允许换魂：不要停脚本，继续用当前武魂打。
                    _lotusSwapDisabled = true;
                    _lotusSwapAt = 0;
                    _lotusSwapTries = 0;
                    _lotusIUsed = false;
                    _lotusLUsed = false;
                    _lotusSkipSkillAt = now + 9000;
                    logLine("[轮回莲台] 连续3次换武魂未被游戏接受，改为只用当前武魂继续");
                    return;
                }
            }
            var current:int = int(me["slotID"]);
            var next:int = 0;
            for (var i:int = 1; i <= _lotusSlotOrder.length; i++)
            {
                var at:int = (_lotusSlotOrder.indexOf(current) + i) % _lotusSlotOrder.length;
                var candidate:int = int(_lotusSlotOrder[at]);
                if (candidate != current) { next = candidate; break; }
            }
            if (next <= 0) { lotusStop("备战席没有可切换的武魂"); return; }
            _lotusNextSlot = next;
            _lotusSwapAt = now;
            try
            {
                // 调用游戏正常的换武魂控制器；它自身仍校验本层允许切换、槽位和冷却。
                ctrl["tryChangeSoul"](next);
            }
            catch (err:Error) { logLine("[轮回莲台] 换武魂未完成：" + err.message); }
        }

        private function _lotusMoveTo(kc:*, me:*, x:Number, y:Number, stopX:Number = 20, stopY:Number = 18):void
        {
            var dx:Number = x - Number(me["x"]);
            var dy:Number = y - Number(me["y"]);
            var want:Array = [];
            var left:int = int(kc["gMoveLeftCode"]), right:int = int(kc["gMoveRightCode"]);
            var up:int = int(kc["gMoveUpCode"]), down:int = int(kc["gMoveDownCode"]);
            if (Math.abs(dx) > stopX) want.push(dx > 0 ? right : left);
            if (Math.abs(dy) > stopY) want.push(dy > 0 ? down : up);
            for each (var old:int in _lotusMoveKeys)
                if (want.indexOf(old) < 0) kc["doKeyUp"](old);
            for each (var key:int in want)
                if (_lotusMoveKeys.indexOf(key) < 0 && key > 0) kc["doKeyDown"](key);
            _lotusMoveKeys = want;
        }

        private function _lotusReleaseKeys():void
        {
            var kc:* = def("control.KeyControl");
            try
            {
                if (kc)
                {
                    _lotusReleaseCast(kc);
                    for each (var key:int in _lotusMoveKeys) kc["doKeyUp"](key);
                }
            }
            catch (ignored:Error) { }
            _lotusMoveKeys = [];
        }

        private function _lotusLogStatus(now:int, s:String):void
        {
            if (now - _lotusLogAt < 3000) return;
            _lotusLogAt = now;
            _lotusState = "战斗中";
            if (_lotusOn) logLine("[轮回莲台] 第" + _lotusAttemptFloor + "层 | " + s + " | 连续失败=" + _lotusFailures + "/10");
        }
