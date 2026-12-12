package
{
    import flash.utils.getTimer;

    // Boss 攻击规避（2026-10-24 用户口径；取代实测无效的怪物静默方案）：
    //   监听"Boss 出手信号"，按 SkillData 的命中几何算出地面危险矩形，
    //   危险窗口内发现自身在框内就沿最近的无墙边缘逃逸。
    //
    // 为什么可行（sj-source 反编译证据）：
    //   伤害由服务器结算（AttackControl.as:178-194 直接写入服务器给的 finalHP），
    //   但**玩家位置是客户端上报的**——Send.sendSkillCMD 带 me.x/me.y/skillReleaseX/Y，
    //   服务器按自己看到的坐标做命中判定。所以**提前走出命中框能真免伤**；
    //   反过来只拦客户端上报没用（怪物 AI 在服务器侧，2026-10-24 实测确认）。
    //
    //   出手信号链（服务器 → 客户端）：
    //     协议 36870 monsterAttackPrepare（Gateway.register 于
    //       net/protocol/fight/CallbackReceiver.as:91）→ 解字节流后调
    //       SkillActOtherRoleControl.monsterPrepareSkill(skillId, monsterId, panelDir, x, y, ...)
    //       （control/skill/SkillActOtherRoleControl.as:97）——**最早的出手信号**，
    //       在 hitDelay 命中之前到达，且自带服务器坐标与朝向。
    //     协议 36866 monsterAttackPlayer（:92）→ monsterCaseSkill（:155），补记一次。
    //     Boss 分支（MonsterInfo.monType 1/2，:115-125）置 SkillData.castByServer = true
    //       后走 BigBossControl.playBossSkill（data/boss/BigBossControl.as:189），
    //       **不写怪物 curSkillID**；普通怪（monType 3）prepareTime>0 时才写
    //       monster.x/y/panelDir/curSkillID。所以轮询 curSkillID 只能覆盖普通怪，
    //       Boss 必须靠协议补丁。
    //
    //   危险区几何与游戏命中判定同源：
    //     SkillHitTestControl.skillHitTest（control/skill/SkillHitTestControl.as:386）
    //       hitTestMethod 1 → HitTestMath.testSkillCube（utils/HitTestMath.as:257）
    //           origin = (caster.x + skill.x * panelDir, caster.y - skill.y)
    //           矩形   = [origin.x, origin.x + rangeX*panelDir] × [origin.y, origin.y - rangeY]
    //       hitTestMethod 2 → testSkillCircle（:250）
    //           中心   = (caster.x + rangeX, caster.y + rangeY)，半径 rangeR
    //   危险窗口 = prepareTime（读条）+ hitDelay（首段命中延迟）+ 余量。
    //
    //   游戏没有预警圈可提前躲（control/buff/server/BuffDamageFloor.as:18-21 只是
    //   命中后才把 actID 强制成 12 倒地），所以规避完全依赖上面的出手信号。
    //
    // 边界：只能躲**能预判的地面矩形/圆形判定**；弹道类 Boss 技能由整屏飞行陷阱
    //   逃逸（FlyingTrapDodge）覆盖，本模块不重复处理。瞬发贴身技能（prepareTime
    //   与 hitDelay 都为 0）反应窗口不足，属已知天花板。
    //
    // 分层：信号层是静态的（进程唯一补丁 + 共享威胁表，Hook.as 启动即安装）；
    //   逃逸层是实例的（每个战斗策略一份超时/放弃/冷却状态）。
    public final class BossDodge
    {
        private static const MARGIN:Number = 34;        // 危险矩形判定边距(px)
        private static const ESCAPE_OUT:Number = 64;    // 逃逸点超出危险边的距离(px)
        private static const LEAD_MS:int = 300;         // 危险窗口前导余量(ms)
        private static const WINDOW_TAIL_MS:int = 250;  // 危险窗口尾随余量(ms)
        private static const TIMEOUT_MS:int = 2000;     // 单次逃逸超时(ms)
        private static const COOLDOWN_MS:int = 3000;    // 逃逸失败后的冷却(ms)

        // —— 信号层（静态，进程唯一）——
        private static var s_installed:Boolean = false;
        private static var s_instance:* = null;
        private static var s_origPrepare:Function = null;
        private static var s_origCase:Function = null;
        private static var s_log:Function = null;
        private static var s_threats:Array = [];
        private static var s_seq:int = 0;
        private static var s_signals:int = 0;
        private static var s_threatsCount:int = 0;

        // —— 逃逸层（实例）——
        private var _resolve:Function;
        private var _log:Function;
        private var _escapeEnd:int = 0;
        private var _escapeKey:String = "";
        private var _dodgeCool:int = 0;
        private var _gaveUp:Object = {};

        public var dodges:int = 0;      // 本实例进入逃逸的总数

        public function BossDodge(resolve:Function, log:Function)
        {
            _resolve = resolve; _log = log;
        }

        public static function get installed():Boolean { return s_installed; }
        public static function get signalCount():int { return s_signals; }
        public static function get threatCount():int { return s_threatsCount; }

        // 幂等安装：游戏本体还没加载（宿主先 boot 再载 SWF，见 BootLoader.as:36）
        // 时类取不到，返回 false 由调用方稍后重试；已装则直接返回 true。
        public static function install(resolve:Function, log:Function):Boolean
        {
            if (s_installed) return true;
            if (log != null) s_log = log;
            // 2026-11-01 实测：getInstance() 首次构造可能抛异常（依赖未就绪），
            // 会阻塞 tickJChain 后续的安装。这里内部捕获并记失败原因。
            try
            {
                var cls:* = resolve("control.skill.SkillActOtherRoleControl");
                var inst:* = cls ? cls["getInstance"]() : null;
                var origP:* = inst ? inst["monsterPrepareSkill"] : null;
                var origC:* = inst ? inst["monsterCaseSkill"] : null;
                if (!origP || !origC)
                {
                    if (s_failReason != "方法不可达") { s_failReason = "方法不可达"; s_log("[Boss规避] 安装中...方法不可达"); }
                    return false;
                }
                s_instance = inst; s_origPrepare = origP; s_origCase = origC;
                var self:BossDodge = new BossDodge(resolve, log);

                // 只包一层实例方法：原实现照常执行（技能动画/回放不受影响），之后按
                // skillId+monsterId 记录危险区。必须用 orig.call(inst, ...)——替换类级
                // 方法会让 this 指向错对象。
                inst["monsterPrepareSkill"] = function(skillId:int, monsterId:int, panelDir:int,
                    x:int, y:int, prevFlag:int, ex:int, ey:int):void
                {
                    origP.call(inst, skillId, monsterId, panelDir, x, y, prevFlag, ex, ey);
                    self.noteThreat(skillId, monsterId, int(panelDir), Number(x), Number(y));
                };
                inst["monsterCaseSkill"] = function(skillId:int, monsterId:int):void
                {
                    origC.call(inst, skillId, monsterId);
                    var mon:* = self.findMonster(monsterId);
                    self.noteThreat(skillId, monsterId,
                        mon && ("panelDir" in mon) ? int(mon["panelDir"]) : 1,
                        mon ? Number(mon["x"]) : 0, mon ? Number(mon["y"]) : 0);
                };
                s_installed = true;
                s_failReason = "";
                if (s_log != null) s_log("[Boss规避] 已启用：监听服务器 Boss 出手信号（协议36870/36866）"
                    + "，按命中几何预判地面危险区并提前走位");
                return true;
            }
            catch (err:Error)
            {
                var reason:String = "异常: " + err.message;
                if (reason != s_failReason) { s_failReason = reason; if (s_log != null) s_log("[Boss规避] 安装中..." + reason); }
            }
            return false;
        }

        private static var s_failReason:String = "";

        public static function uninstall():void
        {
            if (!s_installed) return;
            if (s_instance != null)
            {
                s_instance["monsterPrepareSkill"] = s_origPrepare;
                s_instance["monsterCaseSkill"] = s_origCase;
            }
            s_instance = null; s_origPrepare = null; s_origCase = null;
            s_installed = false;
            s_threats = [];   // 恢复原状：威胁表一并清空
            if (s_log != null) s_log("[Boss规避] 已恢复原方法");
        }

        // 每个策略实例的逃逸状态重置（副本切换/停止时调用）。
        public function reset():void
        {
            _escapeEnd = 0; _escapeKey = ""; _dodgeCool = 0;
            _gaveUp = {}; dodges = 0;
        }

        // 加载/换房暂停：只清当前逃逸意图，保留放弃名单与冷却。
        public function suspend():void
        {
            _escapeEnd = 0; _escapeKey = "";
        }

        public function summary():String
        {
            return "出手信号" + s_signals + "次 / Boss危险区" + s_threatsCount
                + "次 / 进入逃逸" + dodges + "次";
        }

        // 返回逃逸点 {x,y}；本拍无须逃逸返回 null。走位与状态由调用方处理。
        public function escapeTarget(now:int, me:*):Object
        {
            try
            {
                var px:Number = Number(me["x"]), py:Number = Number(me["y"]);
                var d:Object = scanDanger(px, py, now, me);

                if (_escapeEnd > 0 && now >= _escapeEnd)
                {
                    // 逃不出去：多半是被墙或系统禁移区挡住。记入放弃名单+冷却，
                    // 否则会一直空耗走位打不了怪（口径同 FlyingTrapDodge）。
                    if (_escapeKey != "") _gaveUp[_escapeKey] = true;
                    _escapeEnd = 0; _escapeKey = "";
                    _dodgeCool = now + COOLDOWN_MS;
                    if (_log != null) _log("[Boss规避] 逃逸超时放弃 map=" + int(me["mapID"])
                        + " 技能=" + _escapeKey);
                    return null;
                }
                else if (_escapeEnd > 0 && !d)
                {
                    _escapeEnd = 0; _escapeKey = "";  // 危险已消失 → 照常走位
                    return null;
                }
                else if (_escapeEnd > 0)
                {
                    return {x:Number(d["x"]), y:Number(d["y"])};
                }
                else if (d && now >= _dodgeCool)
                {
                    _escapeEnd = now + TIMEOUT_MS;
                    _escapeKey = String(d["key"]);
                    dodges++;
                    if (_log != null) _log("[Boss规避] 进入逃逸 技能=" + _escapeKey
                        + " 目标=(" + Number(d["x"]).toFixed(0) + ","
                        + Number(d["y"]).toFixed(0) + ") map=" + int(me["mapID"]));
                    return {x:Number(d["x"]), y:Number(d["y"])};
                }
            }
            catch (err:Error) { }
            return null;
        }

        // —— 信号处理（静态威胁表）——

        private function noteThreat(skillId:int, monsterId:int, panelDir:int,
            x:Number, y:Number):void
        {
            s_signals++;
            try
            {
                var mon:* = findMonster(monsterId);
                // 封闭类缺字段时 [] 会抛 ReferenceError：用 in 判存在性兜住。
                if (!mon || (("isDead" in mon) && Boolean(mon["isDead"]))) return;
                var gd:* = _resolve("data.GameData");
                var me:* = gd ? gd["me"] : null;
                if (!me) return;
                // 只在同房间生效：威胁记录在信号到达时刻的房间。MonsterData 没有 mapID
                // 字段（封闭类上 [] 取不存在的属性会抛 ReferenceError），用 in 判断兜住。
                var mm:int = mapIdOf(mon), pm:int = mapIdOf(me);
                if (mm > 0 && pm > 0 && mm != pm) return;
                var info:* = bossInfo(mon["classID"]);
                if (!info || int(info["bossType"]) != 1) return;   // 只躲真Boss（口径同 nearestBoss）
                var skill:* = readSkill(skillId);
                if (!skill) return;
                var dir:int = int(panelDir);
                if (dir == 0) dir = 1;
                var mx:Number = Number(x), my:Number = Number(y);
                if (!isFinite(mx) || mx == 0) mx = Number(mon["x"]);
                if (!isFinite(my) || my == 0) my = Number(mon["y"]);
                if (!isFinite(mx) || !isFinite(my)) return;
                var method:int = int(skill["hitTestMethod"]);
                var rx:Number = Number(skill["rangeX"]);
                var ry:Number = Number(skill["rangeY"]);
                var rr:Number = Number(skill["rangeR"]);
                if (rx == 0 && ry == 0 && rr <= 0) return;          // 纯弹道/贴身，无地面矩形
                var box:Object = null;
                if (method == 2 && rr > 0)
                {
                    // testSkillCircle：中心 (caster.x + rangeX, caster.y + rangeY)
                    var cx:Number = mx + rx, cy:Number = my + ry;
                    box = {x0:cx - rr, x1:cx + rr, yLo:cy - rr, yHi:cy + rr};
                }
                else if (method == 1)
                {
                    // testSkillCube：origin = (caster.x + skill.x*dir, caster.y - skill.y)
                    var ox:Number = mx + Number(skill["x"]) * dir;
                    var oy:Number = my - Number(skill["y"]);
                    var fx:Number = ox + rx * dir;
                    var fy:Number = oy - ry;
                    box = {x0:Math.min(ox, fx), x1:Math.max(ox, fx),
                           yLo:Math.min(oy, fy), yHi:Math.max(oy, fy)};
                }
                if (!box) return;
                if (box.x1 <= box.x0 && box.yHi <= box.yLo) return;  // 零面积不躲
                prune(now());
                var key:String = "t" + (++s_seq);
                s_threats.push({key:key, at:now(), window:windowOf(skill), box:box,
                    x:mx, y:my, casterId:int(mon["id"]), social:int(mon["social"]),
                    skillId:int(skillId), monsterId:int(monsterId)});
                s_threatsCount++;
                if (s_threatsCount == 1 || s_threatsCount == 10 || s_threatsCount == 50
                    || s_threatsCount % 200 == 0)
                {
                    if (s_log != null) s_log("[Boss规避] 记入危险区 #" + s_threatsCount
                        + " 技能=" + skillId + " 怪=" + monsterId + " 窗口="
                        + windowOf(skill) + "ms 矩形=[" + box.x0.toFixed(0) + ","
                        + box.yLo.toFixed(0) + " → " + box.x1.toFixed(0) + ","
                        + box.yHi.toFixed(0) + "]");
                }
            }
            catch (err:Error) { }
        }

        // 窗口 = 信号时刻 → prepareTime + hitDelay + 余量。
        private static function windowOf(skill:*):int
        {
            var prepare:int = int(skill["prepareTime"]);
            var delay:Number = Number(skill["hitDelay"]);
            if (!isFinite(delay)) delay = 0;
            return Math.max(600, prepare + int(delay) + LEAD_MS + WINDOW_TAIL_MS);
        }

        private static function now():int { return getTimer(); }

        // 过期威胁清理：威胁表由协议回调写入，只在记录与扫描时顺手清理。
        private static function prune(at:int):void
        {
            for (var i:int = s_threats.length - 1; i >= 0; i--)
            {
                var t:* = s_threats[i];
                if (at > int(t["at"]) + int(t["window"])) s_threats.splice(i, 1);
            }
        }

        private function findMonster(monsterId:int):*
        {
            try
            {
                var gd:* = _resolve("data.GameData");
                var list:* = gd ? gd["g_monsterList"] : null;
                return list ? list["getMonster"](monsterId) : null;
            }
            catch (err:Error) { return null; }
        }

        // RoleData/PlayerData 是封闭类：MonsterData 没声明 mapID，用 [] 取会抛
        // ReferenceError（Error #1010）。先用 in 判存在性，取不到就按 0（不判房间）。
        private static function mapIdOf(role:*):int
        {
            if (!role || !("mapID" in role)) return 0;
            return int(role["mapID"]);
        }

        private function bossInfo(classID:int):*
        {
            try
            {
                var control:* = _resolve("control.data.DataMonsterControl");
                return control ? control["getInstance"]()["getMonInfo"](int(classID)) : null;
            }
            catch (err:Error) { return null; }
        }

        private function readSkill(skillId:int):*
        {
            try
            {
                var gd:* = _resolve("data.GameData");
                var all:* = gd ? gd["g_skillAll"] : null;
                var skill:* = all ? all["getSkill"](int(skillId)) : null;
                if (skill) return skill;
                var data:* = _resolve("control.data.DataSkillControl");
                return data ? data["getInstance"]()["readSimpleSkill"](int(skillId)) : null;
            }
            catch (err:Error) { return null; }
        }

        // —— 危险扫描与逃逸 ——

        // 扫描当前有效的 Boss 危险区，返回自身所处区域的逃逸点；安全时返回 null。
        private function scanDanger(px:Number, py:Number, now:int, me:*):Object
        {
            var myId:int = int(me["id"]);
            var mySocial:int = int(me["social"]);
            prune(now);
            if (s_threats.length == 0) return null;
            var best:Object = null;
            var bestD:Number = Number.MAX_VALUE;
            for (var i:int = 0; i < s_threats.length; i++)
            {
                var t:* = s_threats[i];
                if (!t || !windowActive(t, now)) continue;
                if (int(t["casterId"]) == myId) continue;           // 自己的技能
                if (mySocial != 0 && int(t["social"]) == mySocial) continue; // 己方阵营
                if (_gaveUp[String(t["key"])]) continue;
                if (!inside(px, py, t["box"])) continue;
                var e:Object = escapeEdge(px, py, Number(t["box"]["x0"]), Number(t["box"]["x1"]),
                    Number(t["box"]["yLo"]), Number(t["box"]["yHi"]));
                var dist:Number = Math.abs(px - Number(t["x"])) + Math.abs(py - Number(t["y"]));
                if (!best || dist < bestD)
                {
                    bestD = dist;
                    best = {x:e.x, y:e.y, key:String(t["key"])};
                }
            }
            return best;
        }

        private function windowActive(t:*, now:int):Boolean
        {
            return now >= int(t["at"]) && now <= int(t["at"]) + int(t["window"]);
        }

        // 4 条边按到自身的距离排序，挑第一条前方不被墙挡住的作为逃逸方向。
        // （口径同 FlyingTrapDodge.escapeEdge）
        private function escapeEdge(px:Number, py:Number, x0:Number, x1:Number,
            yLo:Number, yHi:Number):Object
        {
            var cands:Array = [
                {d:px - x0, x:x0 - ESCAPE_OUT, y:py, axis:1, dir:-1},
                {d:x1 - px, x:x1 + ESCAPE_OUT, y:py, axis:1, dir:1},
                {d:py - yLo, x:px, y:yLo - ESCAPE_OUT, axis:2, dir:-1},
                {d:yHi - py, x:px, y:yHi + ESCAPE_OUT, axis:2, dir:1}
            ];
            for (var n:int = 1; n < 4; n++)
            {
                var o:Object = cands[n];
                var m:int = n - 1;
                while (m >= 0 && Number(cands[m]["d"]) > Number(o["d"]))
                { cands[m + 1] = cands[m]; m--; }
                cands[m + 1] = o;
            }
            for (var j:int = 0; j < 4; j++)
                if (!axisBlocked(px, py, int(cands[j]["axis"]), int(cands[j]["dir"])))
                    return {x:Number(cands[j]["x"]), y:Number(cands[j]["y"])};
            return {x:Number(cands[0]["x"]), y:Number(cands[0]["y"])};
        }

        private function inside(px:Number, py:Number, box:*):Boolean
        {
            if (!box) return false;
            return px >= Number(box["x0"]) - MARGIN && px <= Number(box["x1"]) + MARGIN
                && py >= Number(box["yLo"]) - MARGIN && py <= Number(box["yHi"]) + MARGIN;
        }

        private function axisBlocked(px:Number, py:Number, axis:int, dir:int):Boolean
        {
            if (dir == 0) return false;
            var blocked:Boolean = false;
            try
            {
                var cls:* = _resolve("control.map.MapGridControl");
                var grid:* = cls ? cls["getInstance"]() : null;
                if (grid && grid["m_mapGridBtd"])
                {
                    var tx:Number = axis == 1 ? px + dir * 22 : px;
                    var ty:Number = axis == 2 ? py + dir * 18 : py;
                    blocked = !grid["checkCanMove"](tx, ty);
                }
            }
            catch (err:Error) { blocked = false; }
            return blocked;
        }
    }
}
