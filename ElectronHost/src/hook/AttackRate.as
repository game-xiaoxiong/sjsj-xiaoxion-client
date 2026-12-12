package
{
    import flash.utils.clearInterval;
    import flash.utils.getTimer;
    import flash.utils.setInterval;

    // F8 攻击频率调整（2026-11-03，v2 = 最高频率）：
    //   开启后对"攻击键(I / gAttack_2Code)"绑定的技能：
    //     1) coolTime 清零/缩放 → 无视客户端冷却；
    //     2) hitDelay/prepareTime/releaseTime 压到近零 → 每次施放的命中/伤害
    //        立即结算（否则下一次施放 killSkillAct 会顶掉上一次，伤害没触发就白放，
    //        这正是"清CD但看着没变化"的根因：日志显示该技能 cool=0、已每~100ms施放）。
    //   关闭时恢复开启前保存的原值，避免永久副作用。
    //   客户端 CD 唯一拦截点是 SkillMeActControl.isSkillAlowToCast 的 coolTime>0 判定
    //   （SkillMeActControl.as:841）；README 已确认该客户端节拍可上调（命中列表仍按
    //   客户端命中检测上报→服务器结算，不伪造伤害）。
    //   同时输出技能 id+name，便于确认"万像皆幻"对应的技能 ID。
    public final class AttackRate
    {
        // 冷却缩放：0=完全清CD（最高频）；0.5=剩余冷却压半；1=不缩放。
        public var cooldownScale:Number = 0;

        // 命中/动作时序目标值（毫秒）：0=首帧立即结算（最高频）。可调大以保动作。
        public var hitDelayMs:int = 0;

        // 指定技能 ID（0=自动取 I 键绑定的所有技能）。确认"万像皆幻"ID 后可填入。
        public var targetSkillId:int = 0;

        private var _resolve:Function;
        private var _log:Function;
        private var _on:Boolean = false;
        private var _tick:int = -1;
        private var _lastLogAt:int = 0;
        // 开启前的原值备份（关闭时恢复）。
        private var _backup:Array = [];

        public function AttackRate(resolve:Function, log:Function)
        {
            _resolve = resolve;
            _log = log;
        }

        public function get on():Boolean
        {
            return _on;
        }

        // F8 切换：开启时保存原值、施加最高频率参数并启动 40ms 节拍；
        // 关闭时恢复原值并停止节拍。
        public function toggle():Boolean
        {
            _on = !_on;
            if (_on)
            {
                if (_tick < 0) _tick = setInterval(tick, 40);
                info("F8 攻击频率调整(最高) 已开启" + describeTarget()
                    + " 冷却缩放=" + cooldownScale + " 伤害时序=" + hitDelayMs + "ms");
                backupAndApply(true);
            }
            else
            {
                if (_tick >= 0) { clearInterval(_tick); _tick = -1; }
                restore();
                info("F8 攻击频率调整 已关闭（已恢复原值）");
            }
            return _on;
        }

        private function describeTarget():String
        {
            var list:Array = boundSkills();
            if (!list || list.length == 0) return "（当前未绑定I技能）";
            var parts:Array = [];
            for (var i:int = 0; i < list.length; i++)
            {
                parts.push(list[i]["id"] + "(" + list[i]["name"] + ")");
            }
            return " 目标技能=" + parts.join(",");
        }

        // 读取 I 键绑定技能实例数组；targetSkillId>0 时只保留该技能。
        private function boundSkills():Array
        {
            var gd:* = _resolve("data.GameData");
            var kc:* = _resolve("control.KeyControl");
            var sc:* = _resolve("control.player.me.SkillMeActControl");
            if (!gd || !kc || !sc) return null;
            var control:* = sc["getInstance"]();
            var key:int = int(kc["gAttack_2Code"]);
            if (key <= 0) key = 73;
            var ids:* = control["getSkillArrByKeyCode"](key, false);
            var out:Array = [];
            for (var i:int = 0; ids && i < ids.length; i++)
            {
                var id:int = int(ids[i]);
                if (targetSkillId > 0 && id != targetSkillId) continue;
                var skill:* = gd["g_skillList"]["getSkill"](id);
                if (skill && Boolean(skill["castByKey"])) out.push(skill);
            }
            return out;
        }

        private function tick():void
        {
            try { apply(false); }
            catch (e:Error) { }
        }

        // 开启时备份原值并立即施加。
        private function backupAndApply(forceLog:Boolean):void
        {
            _backup = [];
            var list:Array = boundSkills();
            if (!list) return;
            for (var i:int = 0; i < list.length; i++)
            {
                _backup.push({skill:list[i], hitDelay:list[i]["hitDelay"],
                    prepareTime:list[i]["prepareTime"], releaseTime:list[i]["releaseTime"]});
            }
            apply(forceLog);
        }

        // 关闭时恢复开启前原值。
        private function restore():void
        {
            for (var i:int = 0; i < _backup.length; i++)
            {
                var b:* = _backup[i];
                var skill:* = b["skill"];
                try
                {
                    if ("hitDelay" in b) skill["hitDelay"] = b["hitDelay"];
                    if ("prepareTime" in b) skill["prepareTime"] = b["prepareTime"];
                    if ("releaseTime" in b) skill["releaseTime"] = b["releaseTime"];
                }
                catch (e:Error) { }
            }
            _backup = [];
        }

        // 每拍强制最高频率参数：清/缩放冷却 + 压伤害时序。
        private function apply(forceLog:Boolean):void
        {
            if (!_on) return;
            var list:Array = boundSkills();
            if (!list || list.length == 0) return;
            var now:int = getTimer();
            for (var i:int = 0; i < list.length; i++)
            {
                var skill:* = list[i];
                // 1) 冷却
                var cd:Number = Number(skill["coolTime"]);
                if (!isFinite(cd)) continue;
                var scaled:Number = cooldownScale > 0 ? cd * cooldownScale : 0;
                if (skill["coolTime"] != scaled) skill["coolTime"] = scaled;
                // 2) 伤害时序（每次施放立即结算，避免被下一次顶掉）
                if (skill["hitDelay"] != hitDelayMs) skill["hitDelay"] = hitDelayMs;
                if (skill["prepareTime"] != hitDelayMs) skill["prepareTime"] = hitDelayMs;
                if (skill["releaseTime"] != hitDelayMs) skill["releaseTime"] = hitDelayMs;
                if ((forceLog || cd > 0) && now - _lastLogAt > 2000)
                {
                    _lastLogAt = now;
                    info("最高频率 技能=" + skill["id"] + "(" + skill["name"] + ")"
                        + " 冷却=" + cd + "→" + scaled
                        + " 伤害时序=" + hitDelayMs + "ms");
                }
            }
        }

        private function info(msg:String):void
        {
            if (_log != null) _log("[攻击频率] " + msg);
        }
    }
}
