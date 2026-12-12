        // ================================================================
        // F9 手动刷图示范采集（只读记录键盘/鼠标，本地可靠队列上报）
        // —— Hook.as 的片段文件。由 Hook.as 中的
        //     include "farm/ManualCapture.as";
        // 编译期内联进 Hook 类。
        // ================================================================

        // F9只观察真实舞台键盘事件，绝不调用作战/移动/奖励处理。
        private var _demoOn:Boolean = false;
        private var _demoEnabled:Boolean = false;
        private var _demoSegment:int = 0;
        private var _demoSceneAt:int = 0;
        private var _demoTimer:int = -1;
        private var _demoSession:String = "";
        private var _demoEpisode:String = "";
        private var _demoSeq:int = 0;
        private var _demoEpisodeNo:int = 0;
        private var _demoHeld:Object = {};
        private var _demoEvents:Array = [];
        private var _demoFocused:Boolean = true;
        private var _demoDied:Boolean = false;
        private var _demoPartial:Boolean = false;
        private var _demoAwaitLeave:Boolean = false;
        private var _demoOutsideAt:int = 0;
        private var _demoLastState:XML;
        private var _demoQueue:Array = [];
        private var _demoRequest:uint = 0;
        private var _demoPostAt:int = 0;
        private var _demoRetryAt:int = 0;
        private var _demoErrorAt:int = -10000;
        private var _demoSaved:int = 0;
        private var _demoDropped:int = 0;
        private var _demoSessionDropped:int = 0;

        // ===== F9 手动刷图示范（只读采集 + 本地可靠队列） =====
        private function demoActivate(e:Event):void
        {
            _demoFocused = true;
        }

        private function toggleDemo():void
        {
            _demoEnabled = !_demoEnabled;
            if (!_demoEnabled)
            {
                if (_demoOn) demoStop("用户从菜单停止采集");
                else logLine("[后台学习] 用户已暂停采集");
            }
            else
            {
                logLine("[后台学习] 用户从菜单开启采集，进入游戏后记录手动操作");
                if (_demoTimer < 0) _demoTimer = setInterval(demoTick, 250);
                demoTick();
            }
            hudUpdate();
        }

        private function demoAutomation():Boolean
        {
            return _dailyOn || _tmOn || _zcOn || (_mythk && _mythk.capturing) || (_pk && _pk.running);
        }

        private function demoStart():void
        {
            var gd:* = def("data.GameData");
            if (!gd || !gd["me"] || Number(gd["me"]["maxHP"]) <= 0) return;
            _demoSession = String(new Date().time) + "-" + getTimer() + "-" + int(gd["me"]["id"]);
            _demoSeq = 0; _demoEpisodeNo = 0; _demoEpisode = "";
            _demoSessionDropped = 0;
            _demoHeld = {}; _demoEvents = []; _demoSegment++;
            _demoDied = false; _demoAwaitLeave = false; _demoOutsideAt = 0;
            _demoPartial = dailyInFight(); _demoLastState = null;
            _demoOn = true;
            dailyHook(5387);
            dailyHook(5451);
            if (_demoTimer < 0) _demoTimer = setInterval(demoTick, 250);
            logLine("[后台学习] 采集已开始，可从底部菜单停止");
            hudUpdate();
        }

        private function demoStop(reason:String):void
        {
            if (!_demoOn) return;
            if (_demoEpisode) demoFinish("stopped", "F9");
            demoEnqueue("session_end", null, "stopped", "F9");
            _demoOn = false;
            _demoHeld = {}; _demoEvents = [];
            logLine("[F9采集] 停止采集：" + reason + "；已确认保存=" + _demoSaved
                + " 待上传=" + _demoQueue.length + " 缓冲丢弃=" + _demoDropped);
            demoPump();
            hudUpdate();
        }

        private function demoInputFocus():Boolean
        {
            if (!_demoFocused) return false;
            try
            {
                var chat:* = def("control.ui.ChatControl");
                if (chat && chat["getInstance"]()["isInputFocus"]()) return false;
            }
            catch (ignored:Error) {}
            return true;
        }

        private function demoAction(code:int):String
        {
            var kc:* = def("control.KeyControl");
            if (!kc) return "";
            var props:Array = ["gMoveUpCode", "gMoveDownCode", "gMoveLeftCode", "gMoveRightCode", "gAttack_Code", "gJump_Code"];
            var names:Array = ["move_up", "move_down", "move_left", "move_right", "attack", "jump"];
            for (var i:int = 0; i < props.length; i++) if (code > 0 && code == int(kc[props[i]])) return names[i];
            for (i = 1; i <= 8; i++) if (code > 0 && code == int(kc["gAttack_" + i + "Code"])) return "skill_" + i;
            for (i = 1; i <= 6; i++) if (code > 0 && code == int(kc["gUse_" + i + "Code"])) return "use_" + i;
            if (code >= 48 && code <= 57) return "number_" + (code - 48);
            return "";
        }

        private function demoKey(e:KeyboardEvent, down:Boolean):void
        {
            if (!_demoOn || demoAutomation() || !_demoEpisode || !dailyInFight()) return;
            if (!demoInputFocus() || e.ctrlKey || e.altKey)
            {
                _demoHeld = {}; _demoEvents = [];
                _demoSegment++;
                return;
            }
            var name:String = demoAction(int(e.keyCode));
            if (!name) return;
            var code:int = int(e.keyCode);
            if (down && _demoHeld[code]) return; // 操作系统长按重复不算新动作。
            if (!down && !_demoHeld[code]) return; // 焦点/聊天重置后的松键不冒充新示范。
            if (!down && _demoHeld[code]) name = String(_demoHeld[code].action);
            if (down) _demoHeld[code] = {action:name, at:getTimer()};
            else delete _demoHeld[code];
            if (_demoEvents.length < 128)
                _demoEvents.push({action:name, code:code, edge:down ? "down" : "up", at:getTimer(), shift:e.shiftKey});
        }

        private function demoTick():void
        {
            try
            {
                if (_demoOn && (!_demoEnabled || demoAutomation())) demoStop("自动功能运行中，暂停人工示范");
                if (!_demoOn && _demoEnabled && !demoAutomation()) demoStart();
                if (_demoOn)
                {
                    var gd:* = def("data.GameData");
                    var me:* = gd ? gd["me"] : null;
                    var fight:Boolean = me && dailyInFight();
                    if (!fight)
                    {
                        _demoHeld = {}; _demoEvents = [];
                        _demoAwaitLeave = false;
                        if (_demoEpisode)
                        {
                            if (_demoOutsideAt == 0) _demoOutsideAt = getTimer();
                            if (getTimer() - _demoOutsideAt >= 2000)
                                demoFinish(me ? "left" : "disconnected", "scene");
                        }
                        if (me && getTimer() - _demoSceneAt >= 2000)
                        {
                            _demoSceneAt = getTimer();
                            demoEnqueue("context", demoSceneState(me));
                        }
                    }
                    else
                    {
                        _demoOutsideAt = 0;
                        var loading:* = def("ui.loading.FightLoadingControl");
                        if (!_demoAwaitLeave && (!loading || loading["getInstance"]()["checkLoadingComplete"]()))
                        {
                            if (!_demoEpisode && Number(me["HP"]) > 0)
                            {
                                _demoEpisode = _demoSession + ":" + (++_demoEpisodeNo);
                                _demoDied = false;
                                logLine("[F9采集] 开始战斗 episode=" + _demoEpisode + " 武魂=" + me["soulID"] + " 地图=" + me["mapID"]);
                            }
                            if (_demoEpisode)
                            {
                                if (!demoInputFocus()) { _demoHeld = {}; _demoEvents = []; _demoSegment++; }
                                _demoLastState = battleSnapshot(me, _demoSession, _demoEpisode);
                                try { _demoLastState.@dungeon = int(dailyInstance("control.room.RoomControl")["stateData"]["roomType"]); }
                                catch (ignored:Error) {}
                                demoEnqueue("sample", _demoLastState);
                                if (!_demoDied && (Number(me["HP"]) <= 0 || Boolean(me["isDead"])))
                                {
                                    _demoDied = true;
                                    demoEnqueue("death", _demoLastState, "death", "HP");
                                }
                            }
                        }
                    }
                }
                demoPump();
            }
            catch (err:Error)
            {
                if (getTimer() - _demoErrorAt > 10000)
                {
                    _demoErrorAt = getTimer();
                    logLine("[F9采集] 采集异常：" + err.message);
                }
                demoPump();
            }
            if (!_demoEnabled && !_demoOn && !_demoQueue.length && !_demoRequest && _demoTimer >= 0)
            {
                clearInterval(_demoTimer);
                _demoTimer = -1;
            }
        }

        private function demoFinish(outcome:String, source:String):void
        {
            if (!_demoEpisode) return;
            demoEnqueue("finish", _demoLastState, outcome, source);
            logLine("[F9采集] 战斗结束 outcome=" + outcome + " source=" + source + " episode=" + _demoEpisode);
            _demoEpisode = ""; _demoPartial = false;
            _demoHeld = {}; _demoEvents = [];
            _demoAwaitLeave = dailyInFight();
        }

        private function demoEnqueue(kind:String, state:XML, outcome:String = "", source:String = ""):void
        {
            var row:XML = <demo/>;
            row.@session = _demoSession; row.@episode = (kind == "ui" || kind == "context") ? "" : _demoEpisode;
            row.@seq = ++_demoSeq; row.@t = getTimer(); row.@type = kind;
            row.@outcome = outcome; row.@result_source = source;
            row.@partial = _demoPartial ? 1 : 0;
            row.@focused = demoInputFocus() ? 1 : 0;
            row.@segment = _demoSegment;
            row.@controller = "human";
            if (state) row.appendChild(state.copy());
            var input:XML = <input/>;
            if (kind == "sample" || kind == "finish")
            {
                for (var code:String in _demoHeld)
                {
                    var held:XML = <held/>;
                    held.@code = code; held.@action = _demoHeld[code].action;
                    held.@at = _demoHeld[code].at;
                    input.appendChild(held);
                }
                for each (var event:Object in _demoEvents)
                {
                    var key:XML = <key/>;
                    key.@code = event.code; key.@action = event.action;
                    key.@edge = event.edge; key.@at = event.at;
                    key.@shift = event.shift ? 1 : 0;
                    input.appendChild(key);
                }
                _demoEvents = [];
            }
            row.appendChild(input);
            if (_demoQueue.length >= 120)
            {
                // 不移除正在发送的包；重试使用相同session+seq，服务端会去重。
                var dropAt:int = _demoRequest ? 1 : 0;
                for (var i:int = dropAt; i < _demoQueue.length; i++)
                    if (String(XML(_demoQueue[i]).@type) == "sample") { dropAt = i; break; }
                _demoQueue.splice(dropAt, 1);
                _demoDropped++;
                _demoSessionDropped++;
            }
            row.@dropped = _demoSessionDropped;
            _demoQueue.push(row);
        }

        // 主城任务上下文只读留档，不把面板点击伪装成六战术标签。
        private function demoSceneState(me:*):XML
        {
            var state:XML = <state/>;
            state.@map = int(me["mapID"]); state.@session = _demoSession; state.@episode = "";
            var player:XML = <player/>;
            player.@x = Number(me["x"]); player.@y = Number(me["y"]);
            player.@hp = Math.max(0, Number(me["HP"])); player.@max_hp = Number(me["maxHP"]);
            player.@soul = int(me["soulID"]); state.appendChild(player);
            var tasks:XML = <tasks/>;
            try
            {
                var module:* = dailyInstance("func.mission.MissionModule");
                var data:* = module["stateData"];
                tasks.@selected = int(data["taskInfoId"]);
                tasks.@count = int(data["getTaskCount"]());
                tasks.@unfinished = int(data["getUnfinishTaskCount"]());
                tasks.@complete = data["isCurrentShowTaskComplete"] ? 1 : 0;
                for (var i:int = 0; i < Math.min(32, int(tasks.@count)); i++)
                {
                    var mission:* = data["getMissionDataByIndex"](i);
                    if (!mission) continue;
                    var task:XML = <task/>;
                    task.@id = int(mission["taskId"]); task.@state = int(mission["state"]);
                    var conditions:* = mission["subTaskVec"];
                    for (var j:int = 0; conditions && j < Math.min(8, conditions.length); j++)
                    {
                        var condition:* = conditions[j];
                        var progress:XML = <condition/>;
                        progress.@id = int(condition["id"]); progress.@state = int(condition["state"]);
                        progress.@progress = int(condition["progress"]); progress.@total = int(condition["totalProgress"]);
                        task.appendChild(progress);
                    }
                    tasks.appendChild(task);
                }
            }
            catch (ignored:Error) { tasks.@available = 0; }
            state.appendChild(tasks);
            return state;
        }

        private function demoClick(e:MouseEvent):void
        {
            if (!_demoOn || demoAutomation() || !demoInputFocus()) return;
            var target:DisplayObject = e.target as DisplayObject;
            if (!target || target == stage) return;
            var path:Array = [];
            var node:DisplayObject = target;
            while (node && node != stage && path.length < 10)
            {
                if (node == _hud || node == _panel) return;
                path.unshift(getQualifiedClassName(node) + ":" + node.name);
                node = node.parent;
            }
            var gd:* = def("data.GameData");
            if (!gd || !gd["me"]) return;
            _demoSegment++; // 鼠标动作未纳入战斗标签，断开因果配对。
            var state:XML = demoSceneState(gd["me"]);
            var ui:XML = <ui/>;
            ui.@target = path.join("/").substr(0, 1500);
            ui.@x = e.stageX; ui.@y = e.stageY;
            state.appendChild(ui);
            demoEnqueue("ui", state);
        }

        private function demoPump():void
        {
            var now:int = getTimer();
            if (_demoRequest && now - _demoPostAt > 3500)
            {
                battleLink().cancel(_demoRequest);
                _demoRequest = 0; _demoRetryAt = now + 1000;
            }
            if (_demoRequest || !_demoQueue.length || now < _demoRetryAt) return;
            try
            {
                if (!battleLink().ready)
                {
                    if (now - _demoErrorAt > 10000)
                    {
                        _demoErrorAt = now;
                        logLine("[F9采集] 等待本地TCP 127.0.0.1:8767；待上传=" + _demoQueue.length);
                    }
                    return;
                }
                _demoPostAt = now;
                var id:uint = battleLink().request("/observe", XML(_demoQueue[0]),
                    function(reply:XML):void { if (_demoRequest == id) demoUploaded(reply); },
                    function(message:String):void { if (_demoRequest == id) demoUploadError(message); }, 3000);
                _demoRequest = id;
            }
            catch (err:Error) { demoUploadError(err.message); }
        }

        private function demoUploaded(ack:XML):void
        {
            try
            {
                var row:XML = _demoQueue.length ? XML(_demoQueue[0]) : null;
                if (!row || ack.name() != "saved" || String(ack.@session) != String(row.@session)
                    || String(ack.@seq) != String(row.@seq)) { demoUploadError("保存确认不匹配"); return; }
                if (row.name() == "demo" && String(row.@type) == "sample") _demoSaved++;
                _demoQueue.shift(); _demoRequest = 0;
                demoPump();
            }
            catch (err:Error) { demoUploadError(err.message); }
        }

        private function demoUploadError(message:String):void
        {
            _demoRequest = 0; _demoRetryAt = getTimer() + 2000;
            if (getTimer() - _demoErrorAt > 10000)
            {
                _demoErrorAt = getTimer();
                logLine("[F9采集] 本地知识库未确认保存：" + message + "；待上传=" + _demoQueue.length);
            }
        }
