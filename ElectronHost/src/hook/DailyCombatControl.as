package
{
    // I-only executor. No sockets, synthetic hit lists, damage writes or ordinary-attack fallback.
    public class DailyCombatControl
    {
        private var _resolve:Function;
        private var _log:Function;
        private var _moves:Array = [];
        private var _held:int = 0;
        private var _releaseAt:int = 0;
        private var _pressedAt:int = 0;
        private var _attemptAt:int = -10000;
        private var _cast:*;
        private var _me:*;
        private var _map:int = -1;
        private var _soul:int = -1;
        private var _logAt:int = -10000;
        private var _side:int = 1;
        private var _lastStatus:String = "";
        public var status:String = "等待目标";

        public function DailyCombatControl(resolve:Function, log:Function)
        {
            _resolve = resolve; _log = log;
        }

        // 长按中返回 true，供脱困逻辑判断，避免打断蓄力。
        public function get holding():Boolean
        {
            return _held > 0;
        }

        public function reset():void
        {
            var kc:* = _resolve("control.KeyControl");
            if (kc && _held > 0) kc["doKeyUp"](_held);
            _held = 0; _releaseAt = 0; _cast = null;
            move(0, 0);
        }

        public function tick(now:int, target:Object):void
        {
            var gd:* = _resolve("data.GameData"), kc:* = _resolve("control.KeyControl");
            var me:* = gd ? gd["me"] : null;
            if (!me || !kc || Number(me.HP) <= 0 || !target) { reset(); return; }
            if (_me !== me || _map != int(me.mapID) || _soul != int(me.soulID))
            {
                reset(); _me = me; _map = int(me.mapID); _soul = int(me.soulID); _attemptAt = -10000;
            }
            var sc:* = _resolve("control.player.me.SkillMeActControl");
            if (!sc) return;
            var control:* = sc["getInstance"]();
            if (_held > 0)
            {
                // The engine can auto-release accumulateSkillAuto or cancel a held buff itself.
                if (kc["state"] && !kc["state"][_held]) { _held = 0; _cast = null; }
                else if (_releaseAt > 0 && now >= _releaseAt) releaseI();
                else if (_releaseAt == 0 && now - _pressedAt > 1000
                    && int(control["KeepDelayBuffKeyCode"]) != _held && !active(_cast, me)) releaseI();
                else { move(0, 0); show("保持I技能", now); return; }
            }
            var key:int = int(kc["gAttack_2Code"]);
            if (key <= 0) key = 73;
            var ids:* = control["getSkillArrByKeyCode"](key, false);
            var skill:* = null;
            for (var i:int = 0; ids && i < ids.length; i++)
            {
                var candidate:* = gd["g_skillList"]["getSkill"](int(ids[i]));
                if (candidate && candidate["castByKey"]) { skill = candidate; break; }
            }
            if (!skill) { move(0, 0); show("当前没有可用I技能", now); return; }
            var inRange:Boolean = reachable(me, target.role, skill);
            if (active(skill, me))
            {
                // Persistent follow-ups/bullets keep running. Never restart the cast every tick.
                if (!inRange) approach(me, target.role, skill);
                else if (threatened(me) && int(skill.type) != 4) evade(now, me, target);
                else move(0, 0);
                show("I技能持续生效", now); return;
            }
            if (Number(skill.coolTime) <= 0 && DailyCombatRules.affordable(skill, me))
            {
                if (!inRange) { approach(me, target.role, skill); show("进入I技能命中范围", now); return; }
                move(0, 0);
                var face:int = Number(target.x) >= Number(me.x) ? 1 : -1;
                if (int(me.panelDir) != face)
                {
                    var turn:int = int(kc[face > 0 ? "gMoveRightCode" : "gMoveLeftCode"]);
                    kc["doKeyDown"](turn);
                    var mover:* = _resolve("control.player.me.KeyMoveMeControl");
                    if (mover) mover["getInstance"]()["key4DirectionMovePlayer"](turn);
                    kc["doKeyUp"](turn);
                    if (int(me.panelDir) != face) return;
                    if (!reachable(me, target.role, skill)) return;
                }
                if (now - _attemptAt < 350) return;
                _attemptAt = now; _cast = skill; _pressedAt = now;
                var hold:int = DailyCombatRules.holdTime(skill);
                _releaseAt = hold < 0 ? 0 : now + hold;
                _held = key;
                kc["doKeyDown"](key);
                show("释放I技能 " + int(skill.id) + (hold < 0 ? " 长按" : " 保持" + hold + "ms"), now);
                return;
            }
            evade(now, me, target);
            show("I技能冷却/资源不足，避让", now);
        }

        private function releaseI():void
        {
            var kc:* = _resolve("control.KeyControl");
            if (kc && _held > 0) kc["doKeyUp"](_held);
            _held = 0; _cast = null; _releaseAt = 0;
        }

        private function skillChain(skill:*):Array
        {
            var gd:* = _resolve("data.GameData"), result:Array = [], pending:Array = [skill], seen:Object = {};
            while (pending.length && result.length < 24)
            {
                var item:* = pending.shift();
                if (!item || seen[int(item.id)]) continue;
                seen[int(item.id)] = true; result.push(item);
                var next:* = item["nextSkill"];
                for (var i:int = 0; next && i < next.length; i++)
                    if (int(next[i]) > 0) pending.push(gd["g_skillAll"]["getSkill"](int(next[i])));
                if (int(item["completeAutoSkill"]) > 0) pending.push(gd["g_skillAll"]["getSkill"](int(item["completeAutoSkill"])));
            }
            return result;
        }

        private function active(skill:*, me:*):Boolean
        {
            if (!skill) return false;
            var cls:* = _resolve("control.skill.SkillActControl");
            var act:* = cls ? cls["getInstance"]()["getActSkill"](int(me.id)) : null;
            if (!act || act["complete"] || !act["skillData"]) return false;
            var chain:Array = skillChain(skill);
            for (var i:int = 0; i < chain.length; i++) if (int(chain[i].id) == int(act["skillData"]["id"])) return true;
            return false;
        }

        private function reachable(me:*, target:*, skill:*):Boolean
        {
            var cls:* = _resolve("control.skill.SkillHitTestControl");
            var chain:Array = skillChain(skill), geometry:Boolean = false;
            for (var i:int = 0; i < chain.length; i++)
            {
                var item:* = chain[i];
                if (int(item.hitTestMethod) != 1 && int(item.hitTestMethod) != 2) continue;
                if (Number(item.rangeX) == 0 && Number(item.rangeR) == 0) continue;
                geometry = true;
                if (cls && cls["getInstance"]()["skillHitTest"](me, target, item)) return true;
                // Predict facing towards the target without modifying client role data.
                var dx:Number = Math.abs(Number(target.x) - Number(me.x));
                var dy:Number = Math.abs(Number(target.y) - Number(me.y));
                if (int(item.hitTestMethod) == 2 && dx * dx + dy * dy < Number(item.rangeR) * Number(item.rangeR) * .7) return true;
                if (int(item.hitTestMethod) == 1 && dx < Math.abs(Number(item.x) + Number(item.rangeX)) - 12
                    && dy < Math.max(12, Math.abs(Number(item.rangeY)) / 2 - 5)) return true;
            }
            // Buff/projectile-only entries can have no direct hit box. Stay close rather than inventing range.
            return !geometry && Math.abs(Number(target.x) - Number(me.x)) < 100
                && Math.abs(Number(target.y) - Number(me.y)) < 30;
        }

        private function approach(me:*, target:*, skill:*):void
        {
            var dx:Number = Number(target.x) - Number(me.x), dy:Number = Number(target.y) - Number(me.y);
            var chain:Array = skillChain(skill), offsetY:Number = 0;
            for (var i:int = 0; i < chain.length; i++)
            {
                if (int(chain[i].hitTestMethod) == 1 && Number(chain[i].rangeX) > 0)
                {
                    offsetY = Number(chain[i].y) + Number(chain[i].rangeY) / 2;
                    break;
                }
            }
            // The Y offset comes from testSkillCube: casterY - skill.y - rangeY/2.
            var align:Number = Number(target.y) + offsetY - Number(me.y);
            if (Math.abs(align) > 10) move(0, align > 0 ? 1 : -1);
            else move(dx > 0 ? 1 : -1, 0);
        }

        private function threatened(me:*):Boolean
        {
            var targets:Array = BattleTargets.collect(_resolve, me, false);
            var close:int = 0;
            for (var i:int = 0; i < targets.length; i++)
            {
                var role:* = targets[i].role;
                if (Math.abs(Number(role.x) - Number(me.x)) < 180 && Math.abs(Number(role.y) - Number(me.y)) < 65)
                {
                    close++;
                    if (int(role.curSkillID) > 0 || close >= 3) return true;
                }
            }
            var gd:* = _resolve("data.GameData");
            var shots:* = gd["g_shootList"] ? gd["g_shootList"]["getValues"]() : [];
            for (i = 0; i < shots.length; i++)
            {
                var shot:* = shots[i];
                if (!DodgeFilter.isKnockdownShoot(shot)) continue; // 只躲击倒性质的弹道
                if (int(shot.social) == 0 || int(shot.social) == int(me.social) || Number(shot.showDelayTime) > 0) continue;
                if (Math.abs(Number(shot.h) - Number(me.h)) > Math.max(50, Number(shot.rangeZ))) continue;
                for (var dt:int = 0; dt <= 250; dt += 125)
                    if (Math.abs(Number(shot.x) + Number(shot.speedX) * int(shot.dir) * dt - Number(me.x)) < Math.max(30, Math.abs(Number(shot.rangeX)))
                        && Math.abs(Number(shot.y) + Number(shot.speedY) * dt - Number(me.y)) < Math.max(25, Math.abs(Number(shot.rangeY)))) return true;
            }
            return false;
        }

        private function evade(now:int, me:*, target:Object):void
        {
            var dodge:Array = dodgeDir(me);
            if (dodge) move(dodge[0], dodge[1]);
            else if (threatened(me)) { _side = -_side; move(0, _side); }
            else move(0, 0);
        }

        private function dodgeDir(me:*):Array
        {
            var gd:* = _resolve("data.GameData");
            var shots:* = gd["g_shootList"] ? gd["g_shootList"]["getValues"]() : [];
            var best:Array = null, bestGap:Number = 260;
            for (var i:int = 0; i < shots.length; i++)
            {
                var shot:* = shots[i];
                if (!DodgeFilter.isKnockdownShoot(shot)) continue; // 只躲击倒性质的弹道
                if (int(shot.social) == 0 || int(shot.social) == int(me.social) || Number(shot.showDelayTime) > 0) continue;
                if (Math.abs(Number(shot.h) - Number(me.h)) > Math.max(50, Number(shot.rangeZ))) continue;
                if (Number(shot.speedX) != 0)
                {
                    for (var dt1:int = 0; dt1 <= 250; dt1 += 100)
                    {
                        if (Math.abs(Number(shot.x) + Number(shot.speedX) * int(shot.dir) * dt1 - Number(me.x))
                            > Math.max(60, Math.abs(Number(shot.rangeX)) * 2)) break;
                        var gapY:Number = Math.abs(Number(shot.y) - Number(me.y));
                        if (gapY < bestGap) { bestGap = gapY; best = [0, Number(shot.y) < Number(me.y) ? 1 : -1]; }
                        break;
                    }
                }
                else if (Number(shot.speedY) != 0)
                {
                    for (var dt2:int = 0; dt2 <= 250; dt2 += 100)
                    {
                        if (Math.abs(Number(shot.y) + Number(shot.speedY) * dt2 - Number(me.y))
                            > Math.max(60, Math.abs(Number(shot.rangeY)) * 2)) break;
                        var gapX:Number = Math.abs(Number(shot.x) - Number(me.x));
                        if (gapX < bestGap) { bestGap = gapX; best = [Number(shot.x) < Number(me.x) ? 1 : -1, 0]; }
                        break;
                    }
                }
            }
            return best;
        }

        private function move(dx:int, dy:int):void
        {
            var kc:* = _resolve("control.KeyControl");
            if (!kc) return;
            var next:Array = [];
            if (dx) next.push(int(kc[dx > 0 ? "gMoveRightCode" : "gMoveLeftCode"]));
            if (dy) next.push(int(kc[dy > 0 ? "gMoveDownCode" : "gMoveUpCode"]));
            var gd:* = _resolve("data.GameData"), me:* = gd ? gd["me"] : null;
            var cls:* = _resolve("control.map.MapGridControl");
            if (me && cls && (dx || dy))
            {
                var grid:* = cls["getInstance"]();
                if (grid["m_mapGridBtd"] && !grid["checkCanMove"](Number(me.x) + dx * 22, Number(me.y) + dy * 18))
                {
                    next = []; // A destructible blocker is handled as a skill target, not by pressing J.
                }
            }
            for (var i:int = 0; i < _moves.length; i++) if (next.indexOf(_moves[i]) < 0) kc["doKeyUp"](_moves[i]);
            for (i = 0; i < next.length; i++)
                if (next[i] > 0 && (_moves.indexOf(next[i]) < 0 || !kc["state"][next[i]])) kc["doKeyDown"](next[i]);
            _moves = next;
        }

        private function show(value:String, now:int):void
        {
            status = value;
            if (value != _lastStatus || now - _logAt > 5000)
            {
                _lastStatus = value; _logAt = now; _log("[日常I技能] " + value);
            }
        }
    }
}
