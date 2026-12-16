        // ================================================================
        // 功能菜单帮助面板 + 统一运行状态条(HUD) + 面板拖拽 —— Hook.as 的片段文件。
        // 由 Hook.as 中的  include "farm/HudPanel.as";  在编译期内联进 Hook 类。
        // ================================================================


        // ===== 功能菜单帮助 =====
        private static const BUILD_TIME:String = "2026-12-17 00:06:43";
        private static const HELP_LINES:Array = [
            "请使用窗口底部功能菜单点击启动/关闭；Hook 功能快捷键已全部解绑。",
            "【基础】J连、攻频、采集、帧率、AI托管、魂器捕捉、帮助",
            "【刷材料】日常、星魂、天命兽、城池、轮回莲台",
            "【PK】校场PK",
            "【其他】现时活动：双相归一玩法；其他功能：煮酒答题、躲猫猫、一键升级出战武魂",
            "",
            "更新时间：" + BUILD_TIME
        ];

        private var _panel:Sprite;
        private var _title:TextField;
        private var _shown:Boolean = false;
        private var _pollId:int = -1;
        private var _dragging:Boolean = false;
        private var _dragX:Number = 0;
        private var _dragY:Number = 0;
        private var _hud:Sprite;
        private var _hudText:TextField;
        private var _hudPollId:int = -1;

        // ===== 帮助面板 =====
        private function toggleHelp():void
        {
            if (_shown)
            {
                if (_panel && _panel.parent)
                {
                    _panel.parent.removeChild(_panel);
                }
                if (_pollId >= 0)
                {
                    clearInterval(_pollId);
                    _pollId = -1;
                }
                _shown = false;
                return;
            }
            if (!_panel)
            {
                buildPanel();
            }
            _panel.x = 8;
            _panel.y = 60;
            stage.addChild(_panel);
            _shown = true;
            refreshHelp();
            if (_pollId < 0)
            {
                _pollId = setInterval(refreshHelp, 1000);
            }
        }

        private function buildPanel():void
        {
            var w:int = 420;
            var helpH:int = HELP_LINES.length * 17 + 8;
            var top:int = 30;
            var h:int = top + helpH + 10;
            _panel = new Sprite();
            _panel.graphics.lineStyle(1, 0x3d7fd6, 0.9);
            _panel.graphics.beginFill(0x08111e, 0.93);
            _panel.graphics.drawRoundRect(0, 0, w, h, 8, 8);
            _panel.graphics.endFill();
            _panel.graphics.lineStyle(1, 0x3d7fd6, 0.5);
            _panel.graphics.moveTo(8, top - 6);
            _panel.graphics.lineTo(w - 8, top - 6);

            _panel.name = "mytShortcutHelp";
            _title = makeText("功能菜单说明（可拖拽）", 13, 0x9fd0ff, true, "left", w - 20);
            _title.x = 10;
            _title.y = 6;
            _title.mouseEnabled = true;
            _panel.addChild(_title);

            var help:TextField = makeText(HELP_LINES.join("\n"), 11, 0xc8dcf0, false, "left", w - 20);
            help.x = 10;
            help.y = top;
            help.height = helpH;
            help.multiline = true;
            help.wordWrap = true;
            _panel.addChild(help);

            _panel.addEventListener(MouseEvent.MOUSE_DOWN, onDragStart);
        }

        private function refreshHelp():void
        {
            if (!_panel)
            {
                return;
            }
            if (_panel.parent === stage && stage.getChildIndex(_panel) < stage.numChildren - 1)
            {
                stage.addChild(_panel);
            }
        }

        // ===== 统一运行状态条：2026-11-22 用户要求删除所有在游戏图像上显示的遮盖层，
        // 状态条不再绘制（脚本运行状态改由底部 HTML 菜单按钮"停止X/启动X"呈现）。
        private function hudUpdate():void
        {
            if (_hud && _hud.parent)
            {
                _hud.parent.removeChild(_hud);
            }
            if (_hudPollId >= 0)
            {
                clearInterval(_hudPollId);
                _hudPollId = -1;
            }
        }

        private function onDragStart(e:MouseEvent):void
        {
            _dragging = true;
            _dragX = stage.mouseX - _panel.x;
            _dragY = stage.mouseY - _panel.y;
        }

        private function onDragMove(e:MouseEvent):void
        {
            if (!_dragging || !_panel)
            {
                return;
            }
            _panel.x = stage.mouseX - _dragX;
            _panel.y = stage.mouseY - _dragY;
        }

        private function onDragEnd(e:MouseEvent):void
        {
            _dragging = false;
        }
