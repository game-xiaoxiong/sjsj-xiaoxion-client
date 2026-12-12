        // ================================================================
        // 公共基础设施：日志 / 取类 / 文本控件 / FPS附加信息 —— Hook.as 的片段文件。
        // 由 Hook.as 中的  include "farm/Support.as";  在编译期内联进 Hook 类。
        // ================================================================

        private function makeText(text:String, size:int, color:int, bold:Boolean, align:String, width:Number):TextField
        {
            var tf:TextField = new TextField();
            tf.defaultTextFormat = new TextFormat(null, size, color, bold, null, null, null, null, align);
            tf.text = text;
            tf.selectable = false;
            tf.mouseEnabled = false;
            tf.width = width;
            tf.height = size + 7;
            return tf;
        }

        // ===== 日志（已全部移除） =====
        // 2026-11-08 用户确认：所有功能均已测试完毕，日志彻底清除（含日志文件）。
        // logLine/logForce 保留为空函数：模块中数百处调用点无需改动，编译不受影响，
        // 不再产生任何日志文件写入 / HTTP POST / 网络请求。
        private function logLine(msg:String):void { }
        private function logForce(msg:String):void { }

        // FPS 面板追加：出战武魂编号 + 进行中的副本编号（房间 > 日常/F4 目标 > 0）。
        private function fpsExtraText():String
        {
            var soul:String = "-";
            var pass:String = "-";
            try
            {
                var gd:* = def("data.GameData");
                var me:* = gd ? gd["me"] : null;
                if (me) soul = String(int(me["soulID"]));
            }
            catch (e1:Error) { }
            try
            {
                var rc:* = def("control.room.RoomControl");
                var st:* = rc ? rc["getInstance"]()["stateData"] : null;
                var room:int = st ? int(st["roomType"]) : 0;
                if (room > 0) pass = String(room);
            }
            catch (e2:Error) { }
            if (pass == "-")
            {
                if (_tmOn && _tmDungeonList.length)
                    pass = String(int(_tmDungeonList[_tmDungeonIdx])) + "*";
            }
            return "  武魂=" + soul + " 副本=" + pass
                + (_aiAssist ? "　已开启AI托管战斗" : "")
                + (_aiConnecting ? "　正在连接AI战斗端口…" : "")
                + (getTimer() < _aiNoticeUntil ? "　" + _aiNotice : "");
        }

        private function def(name:String):*
        {
            try
            {
                return getDefinitionByName(name);
            }
            catch (e:Error)
            {
                return null;
            }
        }
