        // ================================================================
        // F11 AI 托管战斗（F1/F2/F4 刷图脚本共用）—— Hook.as 的片段文件。
        // 由 Hook.as 中的  include "farm/AIBattle.as";
        // 在编译期内联进 Hook 类。
        //
        // F11 开 → 四个脚本的战斗全部交给本地 TCP 127.0.0.1:8767 的 Python 模型；
        // F11 关 → 四个脚本的战斗全部走本地离线规则核心 FarmFight。
        // 无论哪种，副本的推进流程（进本/结算/退出/奖励）始终由各自脚本负责。
        //
        // 本文件还包含：只读战斗快照 battleSnapshot()（战斗决策与F9采集共用）、
        // 本地 TCP 通道 battleLink()。
        // ================================================================

        private var _battleLink:LocalBattleLink;

        private var _battleAIRequest:uint = 0;
        private var _battleAIAt:int = -5000;
        private var _battleAIUntil:int = 0;
        private var _battleAIMap:int = -1;
        private var _battleAIEpoch:int = 0;
        private var _battleAIKeys:Array = [];
        private var _battleAIMoveKeys:Array = [];
        private var _battleAIMoveUntil:int = 0;
        private var _battleAIControlling:Boolean = false;
        private var _battleAIReleaseAt:int = 0;
        private var _battleAISoul:int = -1;
        private var _battleAISession:String = "";
        private var _battleAILogAt:int = -10000;
        private var _battleAILastAction:String = "";

        // ===== F11 全局战斗托管开关 =====
        private var _aiAssist:Boolean = false;
        private var _aiConnecting:Boolean = false;
        private var _aiConnectAt:int = 0;
        private var _aiNotice:String = "";
        private var _aiNoticeUntil:int = 0;
        private var _aiTickId:int = -1;
        private var _aiScriptLogAt:int = -10000;
        private var _aiSessionAt:int = 0;

        // 100ms 常驻节拍：检查连接并驱动本地模型；离线战斗由各刷图脚本驱动。
        private function aiStart():void
        {
            if (_aiTickId < 0) _aiTickId = setInterval(aiTick, 100);
            logLine("[AI托管] 100ms 战斗节拍已启动；当前模式=" + aiModeName()
                + "（默认关闭AI，可从底部菜单切换）");
        }

        private function aiToggle():void
        {
            aiSet(!(_aiAssist || _aiConnecting), "用户点击菜单");
        }

        private function aiSet(on:Boolean, reason:String):void
        {
            _aiNoticeUntil = 0;
            if (on)
            {
                _aiConnecting = true;
                _aiConnectAt = getTimer();
                battleLink().beginConnect();
                logLine("[AI托管] " + reason + "；正在检查 127.0.0.1:8767，连接成功后开启");
            }
            else
            {
                _aiConnecting = false;
                _aiAssist = false;
                battleAIReset();
                _battleAILastAction = "";
                logLine("[AI托管] " + reason + " → 已关闭；刷图使用本地离线战斗托管");
            }
            if (_frameRateControl) _frameRateControl.refresh();
            hudUpdate();
        }

        private function aiConnectionFailed(reason:String):void
        {
            aiSet(false, "本地AI端口不可用：" + reason);
            _aiNotice = "AI端口127.0.0.1:8767不可用，已关闭AI托管战斗";
            _aiNoticeUntil = getTimer() + 8000;
            logLine("[AI托管] " + _aiNotice + "；" + reason);
            if (_frameRateControl) _frameRateControl.refresh();
        }

        private function aiModeName():String
        {
            return _aiAssist ? "AI托管战斗" : "本地离线战斗";
        }

        // 每次开新脚本/新副本都换一个场次，AI 回包只认同一场次。
        private function aiNewSession(reason:String):void
        {
            _aiSessionAt = getTimer();
            _battleAISession = String(new Date().time);
            _battleAIEpoch = 0;
            battleAIReset();
            logLine("[本地AI] 新战斗场次 session=" + _battleAISession + "（" + reason + "）");
        }

        // 当前是否有“正在战斗的刷图脚本”（F1/F2/F4 任一）。
        private function aiFightActive():Boolean
        {
            if (_zcOn && _zcState == ZC_FIGHT) return true;
            if (_tmOn && _tmState == TM_FIGHT) return true;
            return false;
        }

        // 每场战斗的唯一纪元，用来判断回包是不是上一场的。
        private function aiEpoch():int
        {
            if (_zcOn && _zcState == ZC_FIGHT) return _zcSince;
            if (_tmOn && _tmState == TM_FIGHT) return _tmSince;
            return 0;
        }

        // 只有“开了AI + 有战斗脚本 + TCP已连 + 有怪可打 + 不是服务端推的门”才由AI接管。
        // 只剩传送门时本地接手过图；TCP断开由aiTick提示并关闭AI总开关。
        private function aiOwnsCombat():Boolean
        {
            if (!_aiAssist || !aiFightActive()) return false;
            if (!_battleLink || !_battleLink.connectedNow) return false;
            if (_tmPortalId >= 0 && _tmPortalFrom28724) return false;
            if (!tmNearestMonster()) return false;
            return true;
        }

        // AI 接管时把本地的手动键位全部让出来，避免两套逻辑同时抢按键。
        private function aiStandby():void
        {
            if (_farm) _farm.standby("AI托管战斗");
            if (_tmOn && _tmState == TM_FIGHT) tmReleaseMove();
            var keys:* = def("control.KeyControl");
            if (keys)
            {
                keys["doKeyUp"](int(keys["gAttack_2Code"]) > 0 ? int(keys["gAttack_2Code"]) : 73);
                keys["doKeyUp"](int(keys["gAttack_Code"]) > 0 ? int(keys["gAttack_Code"]) : 74);
            }
            _tmCharging = false;
        }

        private function aiTick():void
        {
            try
            {
                // F11 即使在大厅也检查连接；检查期间继续离线战斗。
                if (_aiConnecting)
                {
                    if (_battleLink.connectedNow)
                    {
                        _aiConnecting = false;
                        _aiAssist = true;
                        logLine("[AI托管] 已开启AI托管战斗；刷图共用本地TCP 127.0.0.1:8767");
                        if (_frameRateControl) _frameRateControl.refresh();
                        hudUpdate();
                    }
                    else if (_battleLink.lastError || getTimer() - _aiConnectAt >= 3500)
                        aiConnectionFailed(_battleLink.lastError ? _battleLink.lastError : "连接超时");
                }
                else if (_aiAssist && (!_battleLink || !_battleLink.connectedNow))
                    aiConnectionFailed(_battleLink ? _battleLink.lastError : "连接不存在");
                var gd:* = def("data.GameData");
                var me:* = gd ? gd["me"] : null;
                if (aiOwnsCombat())
                {
                    var loading:* = def("ui.loading.FightLoadingControl");
                    if (!me || Number(me["HP"]) <= 0
                        || (loading && !loading["getInstance"]()["checkLoadingComplete"]()))
                    {
                        battleAIReset();
                        return;
                    }
                    if (!_battleAISession) aiNewSession("AI接管前补场次");
                    battleAITick(getTimer(), me);
                    return;
                }
                if (_battleAIRequest || _battleAIControlling) battleAIReset();
            }
            catch (err:Error) { battleAIError(err.message); }
        }

        // F1/F2/F4 由各自 500ms 的 tick 调：AI 接管时只留观测日志。
        private function aiScriptWatch(tag:String, now:int, target:Object):void
        {
            if (now - _aiScriptLogAt < 3000) return;
            _aiScriptLogAt = now;
            logLine("[AI托管] " + tag + " 目标=" + (target ? target.id : "-")
                + " 距离=" + (target ? Number(target.dist).toFixed(1) : "-")
                + " TCP=" + (battleLink().ready ? "就绪" : "未连接")
                + " 控制中=" + _battleAIControlling
                + " 指令=" + (_battleAILastAction ? _battleAILastAction : "-")
                + " 场次=" + _battleAISession);
        }

        private function battleLink():LocalBattleLink
        {
            if (!_battleLink) _battleLink = new LocalBattleLink();
            return _battleLink;
        }

        private function battleAIRelease():void
        {
            var kc:* = def("control.KeyControl");
            if (kc) for each (var key:int in _battleAIKeys) kc["doKeyUp"](key);
            if (kc) for each (var moveKey:int in _battleAIMoveKeys) kc["doKeyUp"](moveKey);
            _battleAIKeys = [];
            _battleAIMoveKeys = [];
            _battleAIReleaseAt = 0;
            _battleAIMoveUntil = 0;
            _battleAIControlling = false;
            removeEventListener(Event.ENTER_FRAME, battleAIFrame);
        }

        private function battleAIReset():void
        {
            battleAIRelease();
            if (_battleLink && _battleAIRequest) _battleLink.cancel(_battleAIRequest);
            _battleAIRequest = 0;
            _battleAIUntil = 0;
            _battleAIAt = -5000;
        }

        private function battleAIFrame(e:Event):void
        {
            var gd:* = def("data.GameData");
            var me:* = gd ? gd["me"] : null;
            if (!aiFightActive() || !me || Number(me["HP"]) <= 0
                || int(me["mapID"]) != _battleAIMap || int(me["soulID"]) != _battleAISoul
                || (_tmPortalId >= 0 && _tmPortalFrom28724))
            {
                battleAIRelease();
                return;
            }
            var kc:* = def("control.KeyControl");
            if (getTimer() >= _battleAIReleaseAt)
            {
                if (kc) for each (var key:int in _battleAIKeys) kc["doKeyUp"](key);
                _battleAIKeys = [];
            }
            if (getTimer() >= _battleAIMoveUntil) battleAISetMove([], 0);
            if (!_battleAIKeys.length && !_battleAIMoveKeys.length)
                removeEventListener(Event.ENTER_FRAME, battleAIFrame);
        }

        private function battleAISetMove(keys:Array, until:int):void
        {
            var kc:* = def("control.KeyControl");
            if (!kc) return;
            var key:int;
            for each (key in _battleAIMoveKeys) if (keys.indexOf(key) < 0) kc["doKeyUp"](key);
            for each (key in keys)
                if (key > 0 && (_battleAIMoveKeys.indexOf(key) < 0 || !kc["state"] || !kc["state"][key])) kc["doKeyDown"](key);
            _battleAIMoveKeys = keys;
            _battleAIMoveUntil = until;
        }

        private function battleAITick(now:int, me:*):Boolean
        {
            if (_battleAIControlling && now >= _battleAIUntil) battleAIRelease();
            if ((_battleAIControlling || _battleAIRequest)
                && (int(me["mapID"]) != _battleAIMap || int(me["soulID"]) != _battleAISoul)) battleAIReset();
            // 独立控制循环，每200ms请求；同向移动续租，不每次松手。
            if (_battleAIRequest && now - _battleAIAt > 1300)
            {
                battleLink().cancel(_battleAIRequest);
                battleAIError("TCP请求超时");
            }
            if (!_battleAIRequest && now - _battleAIAt >= 200)
            {
                try
                {
                    if (!battleLink().ready)
                    {
                        if (now - _battleAILogAt > 10000)
                        {
                            _battleAILogAt = now;
                            logLine("[本地AI] 等待本地TCP 127.0.0.1:8767：" + battleLink().lastError);
                        }
                        return now < _battleAIUntil;
                    }
                    _battleAIAt = now;
                    var state:XML = battleSnapshot(me, _battleAISession, _battleAISession + ":" + aiEpoch());
                    _battleAIMap = int(me["mapID"]);
                    _battleAISoul = int(me["soulID"]);
                    _battleAIEpoch = aiEpoch();
                    var id:uint = battleLink().request("/act", state,
                        function(reply:XML):void { if (_battleAIRequest == id) battleAIResult(reply); },
                        function(message:String):void { if (_battleAIRequest == id) battleAIError(message); });
                    _battleAIRequest = id;
                }
                catch (err:Error) { battleAIError(err.message); }
            }
            return now < _battleAIUntil;
        }

        // 读取碰撞网格/弹道数据，不读取屏幕图像；每次发送当前位置周围41×41格。
        private function battleAIMapState(state:XML, me:*, gd:*):void
        {
            try
            {
                var grid:* = dailyInstance("control.map.MapGridControl");
                var cw:int = int(grid["mapGridW"]), ch:int = int(grid["mapGridH"]);
                if (cw > 0 && ch > 0 && grid["m_mapGridBtd"])
                {
                    var node:XML = <grid/>;
                    var ox:int = Math.floor(Number(me["x"]) / cw) - 20;
                    var oy:int = Math.floor(Number(me["y"]) / ch) - 20;
                    node.@x = ox; node.@y = oy;
                    node.@cw = cw; node.@ch = ch;
                    var rows:Array = [];
                    for (var y:int = 0; y < 41; y++)
                    {
                        var row:String = "";
                        for (var x:int = 0; x < 41; x++) row += String(grid["getCellValue"](ox + x, oy + y));
                        rows.push(row);
                    }
                    node.appendChild(rows.join("\n"));
                    state.appendChild(node);
                }
            }
            catch (mapError:Error) { state.@grid_error = "unavailable"; }
            try
            {
                var bullets:* = gd["g_shootList"]["getValues"]();
                var count:int = 0;
                for each (var b:* in bullets)
                {
                    if (!b || int(b["social"]) == 0 || int(b["social"]) == int(me["social"])) continue;
                    if (Number(b["showDelayTime"]) > 0) continue;
                    if (Math.abs(Number(b["x"]) - Number(me["x"])) > 1200
                        || Math.abs(Number(b["y"]) - Number(me["y"])) > 600) continue;
                    var hazard:XML = <hazard/>;
                    hazard.@id = int(b["id"]);
                    hazard.@x = Number(b["x"]); hazard.@y = Number(b["y"]);
                    hazard.@vx = Number(b["speedX"]) * int(b["dir"]);
                    hazard.@vy = Number(b["speedY"]);
                    hazard.@range_x = Number(b["rangeX"]); hazard.@range_y = Number(b["rangeY"]);
                    hazard.@height = Number(b["h"]); hazard.@range_z = Number(b["rangeZ"]);
                    state.appendChild(hazard);
                    if (++count >= 64) break;
                }
            }
            catch (bulletError:Error) { state.@hazard_error = "unavailable"; }
        }

        private function battleAIError(message:String):void
        {
            _battleAIRequest = 0;
            _battleAIAt = getTimer() + 2500;
            _battleAIUntil = 0;
            battleAIRelease();
            if (getTimer() - _battleAILogAt > 10000)
            {
                _battleAILogAt = getTimer();
                logLine("[本地AI] TCP请求失败，回退本地离线规则：" + message);
            }
        }

        private function battleAIResult(a:XML):void
        {
            _battleAIRequest = 0;
            try
            {
                var gd:* = def("data.GameData");
                var me:* = gd ? gd["me"] : null;
                if (!aiFightActive() || aiEpoch() != _battleAIEpoch
                    || !me || int(me["mapID"]) != _battleAIMap || int(me["soulID"]) != _battleAISoul || Number(me["HP"]) <= 0
                    || getTimer() - _battleAIAt > 1200 || (_tmPortalId >= 0 && _tmPortalFrom28724)) return;
                if (a.name() != "action") return;
                if (!a.@dx.length() || !a.@dy.length() || !a.@slot.length() || !a.@hold.length()) return;
                var dx:int = int(a.@dx), dy:int = int(a.@dy), slot:int = int(a.@slot);
                if (dx < -1 || dx > 1 || dy < -1 || dy > 1 || slot < -1 || slot > 6) return;
                if (!tmNearestMonster()) return;
                if (!_battleAIControlling)
                {
                    aiStandby();
                    _battleAIControlling = true;
                    logLine("[本地AI] 已接管战斗 地图=" + me["mapID"] + " 武魂=" + me["soulID"]
                        + " 场次=" + _battleAISession + " 纪元=" + _battleAIEpoch);
                }
                var kc:* = def("control.KeyControl");
                var moves:Array = [];
                var key:int;
                if (dx)
                {
                    key = int(kc[dx > 0 ? "gMoveRightCode" : "gMoveLeftCode"]);
                    if (key > 0) moves.push(key);
                }
                if (dy)
                {
                    key = int(kc[dy > 0 ? "gMoveDownCode" : "gMoveUpCode"]);
                    if (key > 0) moves.push(key);
                }
                var now:int = getTimer();
                // 只有方向变化才松旧键/按新键；正常200ms更新会在350ms租约到期前续上。
                var lease:int = int(a.@lease);
                if (lease <= 0) lease = 350;
                battleAISetMove(moves, now + Math.max(200, Math.min(450, lease)));
                if (moves.length || slot < 0 || now >= _battleAIReleaseAt)
                {
                    for each (key in _battleAIKeys) kc["doKeyUp"](key);
                    _battleAIKeys = [];
                }
                var face:int = int(a.@face);
                if (slot >= 0 && !moves.length && !_battleAIKeys.length && (face == 1 || face == -1))
                {
                    var faceKey:int = int(kc[face > 0 ? "gMoveRightCode" : "gMoveLeftCode"]);
                    if (faceKey > 0)
                    {
                        kc["doKeyDown"](faceKey);
                        dailyInstance("control.player.me.KeyMoveMeControl")["key4DirectionMovePlayer"](faceKey);
                        kc["doKeyUp"](faceKey);
                    }
                }
                if (slot >= 0 && !moves.length && !_battleAIKeys.length)
                {
                    key = int(kc[slot == 0 ? "gAttack_Code" : "gAttack_" + slot + "Code"]);
                    if (key > 0) { kc["doKeyDown"](key); _battleAIKeys.push(key); }
                    _battleAIReleaseAt = now + Math.max(50, Math.min(slot > 0 ? 350 : 180, int(a.@hold)));
                }
                _battleAIUntil = now + 650;
                addEventListener(Event.ENTER_FRAME, battleAIFrame);
                var actionName:String = String(a.@source) + ":" + String(a.@tactic) + ":" + slot;
                if (actionName != _battleAILastAction || getTimer() - _battleAILogAt >= 3000)
                {
                    _battleAILastAction = actionName;
                    _battleAILogAt = getTimer();
                    logLine("[本地AI] " + a.@source + " " + a.@tactic + " slot=" + slot + " move=" + dx + "," + dy
                        + " hold=" + int(a.@hold) + " lease=" + lease);
                }
            }
            catch (err:Error)
            {
                _battleAIUntil = 0;
                battleAIRelease();
                logLine("[本地AI] 执行动作失败：" + err.message);
            }
        }

        // 战斗决策和F9采集共享只读状态，采集不会触发任何游戏操作。
        private function battleSnapshot(me:*, session:String, episode:String):XML
        {
            var gd:* = def("data.GameData");
            var state:XML = <state/>;
            state.@map = int(me["mapID"]);
            state.@session = session; state.@episode = episode;
            var p:XML = <player/>;
            p.@x = Number(me["x"]); p.@y = Number(me["y"]);
            p.@hp = Math.max(0, Number(me["HP"])); p.@max_hp = Number(me["maxHP"]);
            p.@vitality = tmVit(); p.@max_vitality = tmMaxVit();
            p.@soul = int(me["soulID"]);
            p.@mp = Number(me["MP"]); p.@max_mp = Number(me["maxMP"]);
            p.@act = int(me["actID"]); p.@skill = int(me["curSkillID"]);
            p.@dir = int(me["dir"]); p.@facing = int(me["panelDir"]);
            p.@height = Number(me["h"]);
            p.@rage = Number(me["iCurAMP"]); p.@axe = Number(me["curCMP"]);
            p.@energy = Number(me["iCurSPV"]); p.@heroism = Number(me["curEMP"]);
            p.@unrivalled = Number(me["curGMP"]);
            state.appendChild(p);
            var list:Array = BattleTargets.collect(def, me, true);
            var count:int = 0;
            for each (var target:Object in list)
            {
                var m:* = target.role;
                var enemy:XML = target.neutral ? <obstacle/> : <monster/>;
                enemy.@id = target.id; enemy.@x = Number(m["x"]); enemy.@y = Number(m["y"]);
                enemy.@hp = Number(m["HP"]);
                enemy.@act = int(m["actID"]); enemy.@skill = int(m["curSkillID"]);
                enemy.@soul = int(m["soulID"]); enemy.@dir = int(m["panelDir"]);
                enemy.@height = Number(m["h"]);
                if (target.neutral) enemy.@obstacle = int("isObstacle" in m ? m["isObstacle"] : 0);
                var enemySkill:* = gd["g_skillAll"] ? gd["g_skillAll"]["getSkill"](int(m["curSkillID"])) : null;
                if (enemySkill)
                {
                    enemy.@range_x = Number(enemySkill["rangeX"]); enemy.@range_y = Number(enemySkill["rangeY"]);
                }
                state.appendChild(enemy);
                if (++count >= 128) break;
            }
            var kc:* = def("control.KeyControl");
            var sc:* = def("control.player.me.SkillMeActControl");
            for (var slot:int = 1; slot <= 6; slot++)
            {
                var code:int = int(kc["gAttack_" + slot + "Code"]);
                if (code <= 0) continue;
                var ids:* = sc["getInstance"]()["getSkillArrByKeyCode"](code, false);
                if (!ids || !ids.length) continue;
                var sk:* = gd["g_skillList"]["getSkill"](int(ids[0]));
                if (!sk || !Boolean(sk["castByKey"])) continue;
                var skill:XML = <skill/>;
                skill.@slot = slot; skill.@id = int(ids[0]); skill.@cd = Number(sk["coolTime"]);
                skill.@range_x = Number(sk["rangeX"]); skill.@range_y = Number(sk["rangeY"]);
                skill.@charge = Boolean(sk["isKeepDelayBuff"]) ? 1 : 0;
                skill.@cost = Number(sk["consumeMP"]); skill.@resource = int(sk["consumeType"]);
                state.appendChild(skill);
            }
            battleAIMapState(state, me, gd);
            return state;
        }
