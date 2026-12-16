package
{
    import flash.display.DisplayObject;
    import flash.display.DisplayObjectContainer;
    import flash.display.Stage;
    import flash.events.MouseEvent;
    import flash.geom.Point;
    import flash.geom.Rectangle;
    import flash.utils.Dictionary;
    import flash.utils.clearInterval;
    import flash.utils.getQualifiedClassName;
    import flash.utils.getTimer;
    import flash.utils.setInterval;

    // 双相归一活动玩法自动接球（「其他 → 现时活动 → 双相归一玩法」）：
    //   活动本体在游戏侧是 ZhenZhangLiao 面板（顶部按钮 1062 COLLCET_ZHANGLIAO），
    //   「玩法」页签打开的正是元宵小游戏 YuanXiaoPanle（换皮为天狗接月光）：
    //   「开始游戏」→ 服务器开始确认(8418/8419) → 左右移动(A/D 或方向键)接掉落物，
    //   积分达到该关 GoalScore（活动第 1 关为 40）后由游戏自己发完成协议(8420)。
    //   本模块只驱动真实玩法：开面板、点「开始游戏」、用 KeyControl.doKeyDown/doKeyUp
    //   按住/松开 A 或 D 凑到最近的掉落物下方，计分与完成都走游戏自己的碰撞与协议。
    //   本轮内重复直到完成 3 次或当日次数用完（YuanXiaoData.iLeaveTime = 3 - 已玩次数）。
    //   失败（积分不够）不扣次数，自动重试同一轮，最多重试 3 次后停止。
    //
    //   实现要点：不直接读写游戏类的私有字段（AS3 字面量方括号访问私有成员不可靠），
    //   面板/玩家/掉落物/按钮全部经显示列表遍历用公开 API 定位与操作；
    //   每轮结果判定看服务器剩余次数是否减少（结算后刷新 8416 数据）。
    public final class ShuangXiangAuto
    {
        private var _resolve:Function;
        private var _log:Function;
        private var _stage:Stage;

        private var _running:Boolean = false;
        private var _tickId:int = -1;
        private var _errCount:int = 0;

        private var _status:String = "未运行";
        private var _done:int = 0;          // 本次运行已成功完成轮数
        private var _target:int = 0;        // 本次运行目标轮数（min(3, 开始时剩余次数)）
        private var _left:int = 0;          // 服务器剩余次数（YuanXiaoData.iLeaveTime）
        private var _score:int = 0;
        private var _goal:int = 40;
        private var _pass:int = 0;

        private var _heldKey:int = 0;       // 本模块当前按住的键（65=A 左 / 68=D 右）
        private var _heldAt:int = 0;
        private var _lastMoveX:Number = NaN;
        private var _lastMoveAt:int = 0;
        private var _vel:Dictionary = new Dictionary(true);
        private var _panel:DisplayObjectContainer = null;

        private var _inSession:Boolean = false;
        private var _sessionLeave:int = -1;
        private var _endSeen:Boolean = false;
        private var _attempts:int = 0;
        private var _runAt:int = 0;
        private var _lastDataReq:int = 0;
        private var _dataReqs:int = 0;
        private var _lastOpenAt:int = 0;
        private var _lastProgressAt:int = 0;
        private var _startClickAt:int = 0;
        private var _apiFallbackAt:int = 0;

        public function ShuangXiangAuto(resolve:Function, log:Function, stage:Stage)
        {
            _resolve = resolve;
            _log = log;
            _stage = stage;
        }

        public function get running():Boolean { return _running; }
        public function get doneCount():int { return _done; }
        public function get leftTimes():int { return _left; }
        public function get curScore():int { return _score; }
        public function get curGoal():int { return _goal; }
        public function get curPass():int { return _pass; }

        // mytState 用 | 分隔键值对，状态文本里的 | 与 = 必须去掉。
        public function get statusText():String
        {
            return String(_status || "").split("|").join(" ").split("=").join(" ");
        }

        public function toggle():void
        {
            if (_running) stop("已手动停止");
            else start();
        }

        public function start():void
        {
            if (_running) return;
            if (!_stage || !cls("func.yuanxiao.YuanXiaoControl") || !cls("func.yuanxiao.YuanXiaoData"))
            {
                _status = "游戏未就绪，请进入游戏后再试";
                return;
            }
            _running = true;
            _errCount = 0;
            _done = 0;
            _target = 0;
            _attempts = 0;
            _inSession = false;
            _sessionLeave = -1;
            _endSeen = false;
            _dataReqs = 0;
            _lastDataReq = 0;
            _lastOpenAt = 0;
            _panel = null;
            _runAt = getTimer();
            _lastProgressAt = _runAt;
            _startClickAt = 0;
            _apiFallbackAt = 0;
            _heldKey = 0;
            _lastMoveX = NaN;
            _lastMoveAt = 0;
            _vel = new Dictionary(true);
            _status = "准备中，正在打开活动面板…";
            if (_tickId < 0) _tickId = setInterval(tick, 50);
            requestData();
            info("双相归一玩法 已启动（自动完成当日玩法，最多 3 次）");
        }

        public function stop(reason:String):void
        {
            if (_tickId >= 0) { clearInterval(_tickId); _tickId = -1; }
            releaseKeys();
            _running = false;
            _inSession = false;
            _status = reason || "已停止";
            info("双相归一玩法 已停止：" + _status);
        }

        // ============ 主节拍 ============

        private function tick():void
        {
            if (!_running) return;
            try
            {
                tickInner();
            }
            catch (e:Error)
            {
                noteError("主循环", e);
            }
        }

        private function noteError(tag:String, e:Error):void
        {
            _errCount++;
            var msg:String = String(e.message || e).slice(0, 44);
            _status = "运行异常[" + tag + "] " + _errCount + "：" + msg;
            if (_errCount > 120) stop("连续异常已自动停止");
        }

        private function tickInner():void
        {
            var yc:* = instance("func.yuanxiao.YuanXiaoControl");
            var yd:* = instance("func.yuanxiao.YuanXiaoData");
            if (!yc || !yd) return;

            try { _left = int(yd["iLeaveTime"]); } catch (e0:Error) { }
            try { _score = int(yd["iCurYuanXiaoNum"]); } catch (e00:Error) { }
            try { _pass = int(yd["iCurPass"]); } catch (e000:Error) { }
            _goal = goalOf(yd, _pass > 0 ? _pass : 1);

            var panel:DisplayObjectContainer = findPanel();
            var popup:Boolean = false;
            if (panel)
            {
                try { popup = Boolean(panel["isPopUp"]); } catch (e1:Error) { popup = panel["stage"] != null; }
            }
            if (!panel || !popup)
            {
                var now0:int = getTimer();
                if (_left <= 0 && _dataReqs >= 3 && now0 - _runAt > 4000 && !_inSession)
                {
                    stop(_done > 0 ? "今日次数已用完，已完成 " + _done + " 次" : "今日玩法次数已用完");
                    return;
                }
                if (now0 - _lastDataReq >= 1500)
                {
                    _dataReqs++;
                    requestData();
                }
                _status = "正在打开双相归一玩法面板…";
                if (now0 - _lastOpenAt >= 1000)
                {
                    _lastOpenAt = now0;
                    try { yc["openGamePanel"](); }
                    catch (e2:Error) { noteError("打开面板", e2); }
                }
                return;
            }

            var startVis:Boolean = visibleNamed(panel, "fla_mcStartGame");
            var endVis:Boolean = visibleNamed(panel, "fla_mcGetReward");
            var toolVis:Boolean = visibleNamed(panel, "fla_mcTool");

            // ---- 每轮结果判定（看次数是否变化，不看结算文案） ----
            if (_inSession && _sessionLeave > 0)
            {
                if (_left < _sessionLeave)
                {
                    _done++;
                    _attempts = 0;
                    _inSession = false;
                    _endSeen = false;
                    _sessionLeave = -1;
                    _dataReqs = 0;
                    if ((_target > 0 && _done >= _target) || _left <= 0)
                    {
                        stop("已完成 " + _done + " 次，任务结束");
                        return;
                    }
                    _status = "第 " + _done + " 次已完成";
                }
                else if (_endSeen && startVis)
                {
                    _attempts++;
                    _inSession = false;
                    _endSeen = false;
                    _sessionLeave = -1;
                    if (_attempts >= 3)
                    {
                        stop("多次未达标已停止（已完成 " + _done + " 次）");
                        return;
                    }
                    _status = "积分未达标，自动重试本轮 (" + _attempts + "/3)";
                }
            }

            if (endVis)
            {
                releaseKeys();
                if (_inSession) _endSeen = true;
                try
                {
                    var closeBtn:DisplayObject = findByName(panel, "fla_btnClose");
                    if (closeBtn) clickButton(closeBtn);
                }
                catch (e3:Error) { noteError("关结算", e3); }
                var now1:int = getTimer();
                if (now1 - _lastDataReq >= 1500)
                {
                    _dataReqs++;
                    requestData();
                }
                _status = "本轮结束，正在确认结果…";
                return;
            }
            if (toolVis)
            {
                releaseKeys();
                try
                {
                    var nextBtn:DisplayObject = findByName(panel, "fla_btnNextPass");
                    if (nextBtn)
                    {
                        clickButton(nextBtn);
                    }
                    else
                    {
                        yc["onShowScore"]();
                    }
                }
                catch (e4:Error) { noteError("下一关", e4); }
                _status = "进入下一关…";
                return;
            }
            if (startVis)
            {
                releaseKeys();
                try
                {
                    handleStartPanel(panel, yc, yd);
                }
                catch (e5:Error) { noteError("开始界面", e5); }
                return;
            }

            try
            {
                drivePlayer(panel, yd);
            }
            catch (e6:Error) { noteError("接球", e6); }
        }

        private function handleStartPanel(panel:DisplayObjectContainer, yc:*, yd:*):void
        {
            var now:int = getTimer();
            if (_left <= 0)
            {
                if (now - _lastDataReq >= 1200 && _dataReqs < 6)
                {
                    _dataReqs++;
                    requestData();
                    _status = "等待服务器次数数据 (" + _dataReqs + "/6)…";
                    return;
                }
                if (_dataReqs >= 6)
                {
                    stop(_done > 0 ? "今日次数已用完，已完成 " + _done + " 次" : "今日玩法次数已用完");
                }
                return;
            }

            _dataReqs = 0;
            if (_target <= 0) _target = Math.min(3, _left);
            if (_done >= _target)
            {
                stop("已完成 " + _done + " 次，任务结束");
                return;
            }

            _status = "第 " + (_done + 1) + " 次：点击开始游戏（剩余 " + _left + " 次）";
            if (_inSession) return; // 已点过、等开始确认或对局结束，不要重复点
            if (now - _startClickAt <= 700) return;
            _startClickAt = now;

            // 1) 优先走游戏公开 API：onStartGame() 是开始按钮真正的处理函数
            var apiOk:Boolean = false;
            try
            {
                yd["iCurPass"] = 1;
                yc["onStartGame"]();  // 比 clickButton 可靠，直接触发服务器 8418
                apiOk = true;
            }
            catch (eApi:Error) { noteError("onStartGame", eApi); }

            // 2) 兜底：模拟点击按钮（某些版本按钮名不同）
            if (!apiOk || visibleNamed(panel, "fla_mcStartGame"))
            {
                var btn:DisplayObject = findByName(panel, "fla_btnStart");
                if (btn) clickButton(btn);

                // 仍在开始界面 → 备用 API
                if (visibleNamed(panel, "fla_mcStartGame") && now - _apiFallbackAt > 1500)
                {
                    _apiFallbackAt = now;
                    try
                    {
                        yd["iCurPass"] = 1;
                        yc["onOpenNextPass"]();
                    }
                    catch (e:Error) { noteError("开始兜底2", e); }
                }
                return;
            }

            // 3) 成功离开开始界面
            _inSession = true;
            _endSeen = false;
            _sessionLeave = _left;
            _lastProgressAt = now;
        }

        // ============ 接球驱动（显示列表定位） ============

        private function drivePlayer(panel:DisplayObjectContainer, yd:*):void
        {
            var now:int = getTimer();
            _status = "运行中 第 " + (_done + 1) + " 次 积分 " + _score + "/" + _goal
                + " 关卡 " + (_pass > 0 ? _pass : 1) + " 剩余次数 " + _left;

            var playerView:DisplayObject = findByName(panel, "fla_mcPlayers");
            if (!playerView) return;

            // 收集掉落物（面板的直接子物体中类名为 YuanXiaoDrop 的精灵）
            var drops:Array = [];
            var n:int = panel.numChildren;
            for (var ci:int = 0; ci < n; ci++)
            {
                var ch:DisplayObject = panel.getChildAt(ci);
                if (ch && classNameOf(ch).indexOf("YuanXiaoDrop") >= 0) drops.push(ch);
            }

            var hasDrop:Boolean = false;
            for (var hi:int = 0; hi < drops.length; hi++)
            {
                try
                {
                    var hs:* = drops[hi];
                    if (hs && Boolean(hs["isShow"]())) { hasDrop = true; break; }
                }
                catch (e1:Error) { }
            }
            if (hasDrop) _lastProgressAt = now;

            // 卡死恢复：迟迟无进展（开始确认丢失等）→ 关面板重开一轮
            if (_inSession && now - _lastProgressAt > 25000)
            {
                _lastProgressAt = now;
                releaseKeys();
                _inSession = false;
                _endSeen = false;
                _sessionLeave = -1;
                _attempts++;
                if (_attempts >= 3)
                {
                    stop("游戏无响应已停止（已完成 " + _done + " 次）");
                    return;
                }
                _status = "对局无进展，重新打开面板重试…";
                try { instance("func.yuanxiao.YuanXiaoControl")["onClosePanel"](); } catch (e2:Error) { }
                return;
            }

            // 接球热区：玩家命中区（炸弹小/大剪辑）在舞台坐标下的中心
            var hitCx:Number = NaN;
            var hitCy:Number = NaN;
            var hitW:Number = 0;
            var large:Boolean = false;
            try { large = Boolean(yd["iLarge"]); } catch (e3:Error) { }
            var hit:DisplayObject = findHitClip(playerView, large);
            if (hit && hit["stage"])
            {
                try
                {
                    var hb:Rectangle = hit.getBounds(_stage);
                    if (hb && hb.width >= 10)
                    {
                        hitCx = hb.x + hb.width / 2;
                        hitCy = hb.y + hb.height / 2;
                        hitW = hb.width;
                    }
                }
                catch (e4:Error) { }
            }
            if (isNaN(hitCx))
            {
                // 兜底：用玩家视图整体范围中心（命中区不可见取不到时用视图中心近似）
                try
                {
                    var vb:Rectangle = playerView.getBounds(_stage);
                    if (vb && vb.width >= 10)
                    {
                        hitCx = vb.x + vb.width / 2;
                        hitCy = vb.y + vb.height * 0.62;
                        hitW = vb.width;
                    }
                }
                catch (e5:Error) { }
            }
            if (isNaN(hitCx)) return;
            var tol:Number = Math.max(10, hitW * 0.16);

            var speed:int = 305;
            try { speed = Math.max(1, int(yd["iPlayerSpeed"])); } catch (e6:Error) { }

            var bestDx:Number = 0;
            var bestT:Number = Infinity;
            var bestReachT:Number = Infinity;
            var found:Boolean = false;
            var bombDx:Number = 0;
            var bombT:Number = Infinity;

            for (var i:int = 0; i < drops.length; i++)
            {
                var drop:* = drops[i];
                var show:Boolean = false;
                try { show = Boolean(drop["isShow"]()); } catch (e7:Error) { }
                if (!show)
                {
                    delete _vel[drop];
                    continue;
                }
                var item:DisplayObjectContainer = drop.numChildren > 0 ? DisplayObjectContainer(drop.getChildAt(0)) : null;
                if (!item) continue;
                var data:* = null;
                try { data = item["data"]; } catch (e8:Error) { }
                if (!data) continue;

                var p:Point = null;
                try { p = item.localToGlobal(new Point(0, 0)); }
                catch (e9:Error) { p = new Point(Number(data["x"] || 0), Number(data["y"] || 0)); }
                if (!p) continue;

                // 用采样位移估算下落速度
                var rec:Object = _vel[drop];
                var vel:Number = 180;
                if (rec)
                {
                    var dt:Number = (now - int(rec["t"])) / 1000;
                    if (dt >= 0.01)
                    {
                        var v:Number = (p.y - Number(rec["y"])) / dt;
                        vel = v * 0.5 + Number(rec["v"]) * 0.5;
                    }
                    else
                    {
                        vel = Number(rec["v"]);
                    }
                }
                _vel[drop] = { y: p.y, t: now, v: vel };

                if (vel <= 10) continue;
                var tCatch:Number = (hitCy - p.y) / vel;
                if (tCatch < -0.6) continue;
                var dx:Number = p.x - hitCx;

                // 炸弹类(Type==1)尽量避开：私有字段取不到时按普通掉落处理（会短暂眩晕，可恢复）
                var typ:int = 0;
                var obj:* = priv(drop, "m_objDrop");
                if (obj) { try { typ = int(obj["Type"]); } catch (e10:Error) { } }
                if (typ == 1)
                {
                    if (tCatch < bombT) { bombT = tCatch; bombDx = dx; }
                    continue;
                }

                var reach:Number = speed * Math.max(tCatch, 0) * 0.92 + tol;
                if (Math.abs(dx) <= reach && tCatch < bestReachT)
                {
                    bestReachT = tCatch;
                    bestDx = dx;
                    found = true;
                }
                else if (!found && tCatch < bestT)
                {
                    bestT = tCatch;
                    bestDx = dx;
                }
            }
            if (!found && bestT < Infinity) found = true;

            var desired:int = 0;
            if (found)
            {
                if (bestDx > tol) desired = 68;
                else if (bestDx < -tol) desired = 65;
            }
            else if (bombT < 1.0 && Math.abs(bombDx) < hitW * 0.6 + 50)
            {
                desired = bombDx >= 0 ? 65 : 68;
            }

            setHeld(desired, playerView);
        }

        private function setHeld(dir:int, playerView:DisplayObject):void
        {
            var kc:* = cls("control.KeyControl");
            if (!kc) return;
            var now:int = getTimer();
            var playerX:Number = NaN;
            if (playerView) { try { playerX = Number(playerView.x); } catch (e0:Error) { } }

            if (dir == _heldKey && dir != 0)
            {
                // 游戏偶尔会漏掉 keyDown，或切换界面后清空按键状态。
                // 用玩家实际位置判断是否还在移动；停住时短暂松开再按，重新触发游戏监听器。
                if (!isNaN(playerX))
                {
                    if (isNaN(_lastMoveX) || Math.abs(playerX - _lastMoveX) > 1)
                    {
                        _lastMoveX = playerX;
                        _lastMoveAt = now;
                    }
                    else if (_lastMoveAt == 0)
                    {
                        _lastMoveAt = now;
                    }
                    else if (now - _lastMoveAt >= 500 && now - _heldAt >= 500)
                    {
                        try { kc["doKeyUp"](dir); } catch (e1:Error) { }
                        try { kc["doKeyDown"](dir); } catch (e2:Error) { }
                        _heldAt = now;
                        _lastMoveAt = now;
                        _lastMoveX = playerX;
                        info("检测到接球角色停滞，已重新触发移动按键");
                    }
                }
                return;
            }

            if (_heldKey != 0)
            {
                try { kc["doKeyUp"](_heldKey); } catch (e3:Error) { }
                _heldKey = 0;
            }
            _lastMoveX = NaN;
            _lastMoveAt = 0;
            if (dir != 0)
            {
                try { kc["doKeyDown"](dir); } catch (e4:Error) { }
                _heldKey = dir;
                _heldAt = now;
                _lastMoveX = playerX;
                _lastMoveAt = now;
            }
        }

        private function releaseKeys():void
        {
            var kc:* = cls("control.KeyControl");
            if (!kc) return;
            if (_heldKey != 0)
            {
                try { kc["doKeyUp"](_heldKey); } catch (e:Error) { }
                _heldKey = 0;
            }
            _lastMoveX = NaN;
            _lastMoveAt = 0;
        }

        // ============ 显示列表定位（只用公开 API） ============

        private function findPanel():DisplayObjectContainer
        {
            // 缓存的面板仍在舞台上且可见 → 直接用
            if (_panel && _panel["stage"] != null)
            {
                try { if (Boolean(_panel["visible"])) return _panel; } catch (e:Error) { }
            }
            _panel = null;
            if (!_stage) return null;

            // 遍历舞台找 所有 YuanXiaoPanle，取 visible=true 且 stage 不为空的那个
            var candidates:Array = [];
            findAllByClass(_stage, "YuanXiaoPanle", candidates);
            for (var i:int = 0; i < candidates.length; i++)
            {
                var p:DisplayObjectContainer = candidates[i] as DisplayObjectContainer;
                if (p && p["stage"] != null)
                {
                    try { if (Boolean(p["visible"])) { _panel = p; return _panel; } } catch (e2:Error) { }
                }
            }
            // 兜底：取第一个在舞台上的
            for (var j:int = 0; j < candidates.length; j++)
            {
                var p2:DisplayObjectContainer = candidates[j] as DisplayObjectContainer;
                if (p2 && p2["stage"] != null) { _panel = p2; return _panel; }
            }
            return null;
        }

        private function findAllByClass(root:DisplayObject, classFragment:String, out:Array):void
        {
            if (!root) return;
            if (classNameOf(root).indexOf(classFragment) >= 0) out.push(root);
            var cont:DisplayObjectContainer = root as DisplayObjectContainer;
            if (!cont) return;
            for (var i:int = 0; i < cont.numChildren; i++)
            {
                findAllByClass(cont.getChildAt(i), classFragment, out);
            }
        }

        private function classNameOf(o:Object):String
        {
            try { return String(getQualifiedClassName(o)); } catch (e:Error) { return ""; }
            return "";
        }

        private function findByClass(root:DisplayObject, classFragment:String):DisplayObject
        {
            if (!root) return null;
            if (classNameOf(root).indexOf(classFragment) >= 0) return root;
            var cont:DisplayObjectContainer = root as DisplayObjectContainer;
            if (!cont) return null;
            for (var i:int = 0; i < cont.numChildren; i++)
            {
                var hit:DisplayObject = findByClass(cont.getChildAt(i), classFragment);
                if (hit) return hit;
            }
            return null;
        }

        private function findByName(root:DisplayObject, name:String):DisplayObject
        {
            if (!root) return null;
            if (root.name == name) return root;
            var cont:DisplayObjectContainer = root as DisplayObjectContainer;
            if (!cont) return null;
            for (var i:int = 0; i < cont.numChildren; i++)
            {
                var hit:DisplayObject = findByName(cont.getChildAt(i), name);
                if (hit) return hit;
            }
            return null;
        }

        private function visibleNamed(root:DisplayObject, name:String):Boolean
        {
            var o:DisplayObject = findByName(root, name);
            return Boolean(o && o.visible);
        }

        private function findHitClip(playerView:DisplayObject, large:Boolean):DisplayObject
        {
            var suffix:String = large ? "Large" : "Little";
            var names:Array = [
                "fla_mcBombNV" + suffix,
                "fla_mcBombNA" + suffix,
                "fla_mcBombNVLarge", "fla_mcBombNAMLittle",
                "fla_mcBombNVLittle", "fla_mcBombNANLarge", "fla_mcBombNAMLittle", "fla_mcBombNVLarge"
            ];
            for (var i:int = 0; i < names.length; i++)
            {
                var clip:DisplayObject = findByName(playerView, String(names[i]));
                if (clip) return clip;
            }
            return null;
        }

        // ============ 工具 ============

        private function priv(obj:*, name:String):*
        {
            // 用变量字符串做动态查找（命名空间 * 可匹配私有成员），字面量查找只匹配 public
            var k:String = name;
            try { return obj[k]; } catch (e:Error) { return undefined; }
            return undefined;
        }

        private function requestData():void
        {
            var fs:* = cls("net.protocol.fishGame.FishGameSend");
            if (fs)
            {
                try { fs["requestFishGameData"](); } catch (e:Error) { }
            }
            _lastDataReq = getTimer();
        }

        private function goalOf(yd:*, passId:int):int
        {
            try
            {
                var info:* = yd["onGetPassInfoByPassId"](passId);
                if (info && int(info["GoalScore"]) > 0) return int(info["GoalScore"]);
            }
            catch (e:Error) { }
            return _goal > 0 ? _goal : 40;
        }

        private function clickButton(btn:DisplayObject):void
        {
            try
            {
                btn.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true, false));
            }
            catch (e:Error) { }
        }

        private function cls(name:String):*
        {
            try { return _resolve(name); } catch (e:Error) { return null; }
            return null;
        }

        private function instance(name:String):*
        {
            var c:* = cls(name);
            if (!c) return null;
            try { return c["getInstance"](); } catch (e:Error) { return null; }
            return null;
        }

        private function info(msg:String):void
        {
            if (_log != null) _log("[双相归一] " + msg);
        }
    }
}
