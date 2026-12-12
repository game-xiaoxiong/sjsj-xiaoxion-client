package
{
    import flash.display.Sprite;
    import flash.display.Stage;
    import flash.events.Event;
    import flash.events.MouseEvent;
    import flash.system.ApplicationDomain;
    import flash.text.TextField;
    import flash.text.TextFormat;
    import flash.utils.getDefinitionByName;
    import flash.utils.getQualifiedClassName;
    import flash.utils.getTimer;

    // Start at 60 after login; the bottom menu cycles 30/60/120/180. Measure ENTER_FRAME updates,
    // not display presentation, and preserve the target across scene resets.
    public class FrameRateControl
    {
        // 单帧停顿探测阈值：超过即打一条诊断（限频）。用于定位"打开数量输入弹框偶尔卡住"
        // 一类的渲染停顿——打出的 stage 最上层是谁，可直接判断有没有撞上游戏弹框。
        private static const STALL_MS:int = 300;
        private static const STALL_LOG_MS:int = 5000;

        private var _stage:Stage;
        private var _log:Function;
        private var _enabled:Boolean = false;
        private var _nextCheck:int = 0;
        private var _since:int;
        private var _frames:int = 0;
        private var _reportAt:int = -1;
        // 2026-11-29 卡顿优化：默认 30 FPS（原来是 60）。
        // 多开时每个窗口的渲染量接近翻倍，降到 30 可显著减少 CPU 争用。
        private var _target:int = 30;
        private var _actual:Number = -1;
        private var _overlay:Sprite;
        private var _text:TextField;
        private var _info:Function;
        private var _lastFrameAt:int = -1;
        private var _lastStallAt:int = -1000000;
        // 2026-11-22 用户要求：删除所有在游戏图像上显示的遮盖层（含 FPS 浮层）。
        // 帧率控制本身保留（菜单"帧率"按钮仍可循环 30/60/120/180），只不再绘制浮层。
        private var _visible:Boolean = false;
        private var _dragging:Boolean = false;
        private var _dragOffX:Number = 0;
        private var _dragOffY:Number = 0;

        // info 返回追加在 FPS 后面的文本（出战武魂编号 / 进行中的副本编号）。
        public function FrameRateControl(stage:Stage, log:Function, info:Function = null)
        {
            _stage = stage;
            _log = log;
            _info = info;
            stage.addEventListener(Event.ENTER_FRAME, onFrame, false, 1000);
            stage.addEventListener(Event.EXIT_FRAME, enforceRate);
            stage.addEventListener(Event.DEACTIVATE, resetSample);
            stage.addEventListener(Event.ACTIVATE, resetSample);
        }

        private function enforceRate(e:Event):void
        {
            if (_enabled && _stage.frameRate != _target) _stage.frameRate = _target;
        }

        private function onFrame(e:Event):void
        {
            var now:int;
            if (!_enabled)
            {
                now = getTimer();
                if (now < _nextCheck) return;
                _nextCheck = now + 250;
                try
                {
                    if (!ApplicationDomain.currentDomain.hasDefinition("data.GameData")) return;
                    var gd:* = getDefinitionByName("data.GameData");
                    if (!gd["me"] || Number(gd["me"]["maxHP"]) <= 0) return;
                }
                catch (ignored:Error) { return; }
                _enabled = true;
                _since = now;
                _reportAt = now + 3000;
                _stage.frameRate = _target;
                showRate();
                _log("[帧率] 进入游戏，已自动设为 30 FPS（多开优化；菜单可循环 30/60/120/180）");
                return;
            }
            enforceRate(e);
            _frames++;
            now = getTimer();
            stallCheck(now);
            if (now - _since < 1000) return;
            _actual = _frames * 1000 / (now - _since);
            _frames = 0;
            _since = now;
            showRate();
            if (_reportAt >= 0 && now >= _reportAt)
            {
                _reportAt = -1;
                _log("[帧率采样] target=" + _target + " stage=" + _stage.frameRate
                    + " actual=" + _actual.toFixed(1));
            }
        }

        // 窗口底部菜单"帧率"按钮：循环 30/60/120/180。
        public function toggleRate():void
        {
            if (!_enabled) return;
            _target = _target == 30 ? 60 : (_target == 60 ? 120 : (_target == 120 ? 180 : 30));
            _stage.frameRate = _target;
            _frames = 0;
            _since = getTimer();
            _actual = -1;
            _reportAt = _since + 3000;
            showRate();
            _log("[帧率切换] target=" + _target);
        }

        public function get targetRate():int { return _target; }

        private function resetSample(e:Event):void
        {
            _frames = 0;
            _since = getTimer();
            _actual = -1;
            // 窗口失焦期间不派发鼠标事件，拖拽必须中止，否则 MOUSE_UP 永远不来、
            // stage 上会残留 MOVE/UP 监听。
            if (_dragging)
            {
                _dragging = false;
                _stage.removeEventListener(MouseEvent.MOUSE_MOVE, onOverlayMove);
                _stage.removeEventListener(MouseEvent.MOUSE_UP, onOverlayUp);
            }
        }

        public function refresh():void
        {
            if (_enabled) showRate();
        }

        // 单帧停顿诊断（2026-10-24 用户反馈"打开兑换数量弹框偶尔卡住"）：
        // 帧间隔 >= STALL_MS 打一条，附 stage 最上层是谁。这条日志能直接区分
        // "渲染真的停了"（gap 很大）与"只是输入不响应"，以及当时最上层是游戏弹框
        // 还是我们自己的浮层（后者说明我们还在抢 display list）。
        private function stallCheck(now:int):void
        {
            if (_lastFrameAt > 0)
            {
                var gap:int = now - _lastFrameAt;
                if (gap >= STALL_MS && now - _lastStallAt > STALL_LOG_MS)
                {
                    _lastStallAt = now;
                    _log("[帧率] 单帧停顿 " + gap + "ms；stage最上层=" + topOfStage());
                }
            }
            _lastFrameAt = now;
        }

        // stage 最上层子对象（类名:名称），取不到时返回 "?"。
        private function topOfStage():String
        {
            var result:String = "?";
            try
            {
                var n:int = _stage.numChildren;
                if (n <= 0) return "空";
                var o:* = _stage.getChildAt(n - 1);
                if (!o) return "?";
                result = getQualifiedClassName(o);
                var nm:* = o["name"];
                if (nm != null && nm != "") result = result + ":" + nm;
            }
            catch (e:Error) { }
            return result;
        }

        // 浮层拖拽：按住浮层本体拖动，位置在本次游戏会话内保留。
        private function onOverlayDown(e:MouseEvent):void
        {
            _dragging = true;
            _dragOffX = _stage.mouseX - _overlay.x;
            _dragOffY = _stage.mouseY - _overlay.y;
            // 挡掉这一击，避免拖拽起点上的游戏按钮被误触。
            e.preventDefault();
            e.stopImmediatePropagation();
            _stage.addEventListener(MouseEvent.MOUSE_MOVE, onOverlayMove);
            _stage.addEventListener(MouseEvent.MOUSE_UP, onOverlayUp);
        }

        private function onOverlayMove(e:MouseEvent):void
        {
            if (!_dragging) return;
            _overlay.x = _stage.mouseX - _dragOffX;
            _overlay.y = _stage.mouseY - _dragOffY;
        }

        private function onOverlayUp(e:MouseEvent):void
        {
            _dragging = false;
            _stage.removeEventListener(MouseEvent.MOUSE_MOVE, onOverlayMove);
            _stage.removeEventListener(MouseEvent.MOUSE_UP, onOverlayUp);
        }

        private function showRate():void
        {
            if (!_visible) return;
            if (!_overlay)
            {
                _overlay = new Sprite();
                _overlay.name = "mytFrameRateOverlay";
                _overlay.x = 4;
                _overlay.y = 4;
                // mouseEnabled 打开是为了拖拽；代价是这块约 220x20 的区域会挡住下面的
                // 点击；帧率浮层可拖拽到不遮挡的位置。
                _overlay.mouseEnabled = true;
                _overlay.mouseChildren = false;
                _overlay.addEventListener(MouseEvent.MOUSE_DOWN, onOverlayDown);
                _text = new TextField();
                _text.defaultTextFormat = new TextFormat("_sans", 11, 0xffffff);
                _text.x = 4;
                _text.y = 1;
                _text.height = 18;
                _text.selectable = false;
                _overlay.addChild(_text);
            }
            var extra:String = "";
            if (_info != null)
            {
                try { extra = String(_info()); }
                catch (e:Error) { extra = ""; }
            }
            _text.text = "FPS " + (_actual < 0 ? "--" : _actual.toFixed(1)) + " / " + _target + extra;
            _text.width = Math.ceil(_text.textWidth) + 8;
            _overlay.graphics.clear();
            _overlay.graphics.beginFill(0x000000, 0.22);
            _overlay.graphics.drawRoundRect(0, 0, _text.width + 8, 20, 4, 4);
            _overlay.graphics.endFill();
            // 只在被场景重置摘掉时重新挂回 stage；不抢 display list 顶端。
            // 旧写法是"不是最上层就 addChild"，每秒一次——游戏打开兑换/确认之类的
            // 弹框时把它设为最上层，下一拍我们把它压回上层，两边互相抢，每次都触发
            // 子树 FULL_CHANGED 重排。浮层本身 mouseEnabled=false 不挡点击，但会和
            // 游戏弹框的输入控件抢帧（用户实测：打开"请确认您要兑换的数量"这类输入
            // 弹框偶尔卡住，切一下窗口才恢复）。让位给游戏弹框，FPS 文字偶被游戏 UI
            // 盖住是纯视觉代价，远轻于抢帧。
            if (_overlay.parent != _stage)
                _stage.addChild(_overlay);
        }
    }
}
