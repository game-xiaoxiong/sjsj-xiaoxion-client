package
{
    // 整屏飞行陷阱逃逸（F1-F4 统一战斗策略共用，2026-10-23 用户口径）：
    //   只躲"正在飞行(speedX/speedY≠0) 且判定带跨度≥0.8屏宽/高"的敌方击倒弹；
    //   普通小弹、原地落点/静态陷阱一律不躲（站桩挪位已整体删除）。
    //
    // 判定带算法与 RoleBulletControl.checkExitShootBlockArea、HitTestMath.hitTest
    // 一致，并把一小段剩余弹道并入做预判；发现自己在危险矩形里就返回最近且不被
    // 墙挡住的边的逃逸点，走位由调用方处理。逃逸超时记入放弃名单+冷却。
    public final class FlyingTrapDodge
    {
        private static const SCREEN_W:Number = 960;   // 整屏宽度参考值(px)
        private static const SCREEN_H:Number = 540;   // 整屏高度参考值(px)
        private static const SIZE_RATIO:Number = 0.8; // 判定带≥0.8屏才算整屏陷阱
        private static const DODGE_MARGIN:Number = 34;  // 危险矩形判定边距(px)
        private static const DODGE_ESCAPE:Number = 64;  // 逃逸点超出危险边的距离(px)
        private static const DODGE_AHEAD:int = 180;     // 并入判定的预判弹道时长(ms)
        private static const DODGE_TIMEOUT:int = 1500;  // 单次逃逸超时(ms)
        private static const DODGE_COOLDOWN:int = 3000; // 逃逸失败后的冷却(ms)

        private var _resolve:Function;
        private var _log:Function;
        private var _escapeEnd:int = 0;           // 0=未在逃逸
        private var _escapeId:int = 0;            // 当前逃逸的弹道id(超时记入放弃名单)
        private var _dodgeCool:int = 0;           // 逃逸失败后的冷却截止时间
        private var _dodgeGaveUp:Object = {};     // 逃不出去的弹道id(本图内不再尝试)

        public function FlyingTrapDodge(resolve:Function, log:Function)
        {
            _resolve = resolve; _log = log;
        }

        public function reset():void
        {
            _escapeEnd = 0; _escapeId = 0; _dodgeCool = 0; _dodgeGaveUp = {};
        }

        public function suspend():void
        {
            _escapeEnd = 0; _escapeId = 0;
        }

        // 返回逃逸点 {x,y}；本拍无须逃逸返回 null。走位与状态由调用方处理。
        public function escapeTarget(now:int, me:*):Object
        {
            try
            {
                var px:Number = Number(me["x"]), py:Number = Number(me["y"]);
                var d:Object = scanDanger(me, px, py);
                if (d) _escapeId = int(d["id"]);
                if (_escapeEnd > 0 && now >= _escapeEnd)
                {
                    // 逃不出去：多半是被墙或系统禁移区(子弹blockArea拒绝进出)挡住了。
                    // 记入放弃名单+冷却，否则会一直空耗走位打不了怪。
                    if (_escapeId > 0) _dodgeGaveUp[String(_escapeId)] = true;
                    _escapeEnd = 0; _escapeId = 0;
                    _dodgeCool = now + DODGE_COOLDOWN;
                    if (_log != null) _log("[陷阱逃逸] 逃逸超时放弃 map=" + int(me["mapID"]));
                }
                else if (_escapeEnd > 0 && !d)
                {
                    _escapeEnd = 0; _escapeId = 0; // 危险已消失(弹道飞过/被打掉)→照常走位
                }
                else if (_escapeEnd > 0)
                {
                    return {x:Number(d["x"]), y:Number(d["y"])};
                }
                else if (d && now >= _dodgeCool)
                {
                    _escapeEnd = now + DODGE_TIMEOUT;
                    return {x:Number(d["x"]), y:Number(d["y"])};
                }
            }
            catch (err:Error) { }
            return null;
        }

        // 扫描敌方弹道，返回最近危险矩形的逃逸点；安全时返回null。
        private function scanDanger(me:*, px:Number, py:Number):Object
        {
            var gd:* = _resolve("data.GameData");
            var list:* = gd ? gd["g_shootList"] : null;
            var vals:Array = list ? list["getValues"]() : null;
            if (!vals) return null;
            var myId:int = int(me["id"]);
            var mySocial:int = int(me["social"]);
            var best:Object = null;
            var bestD:Number = Number.MAX_VALUE;
            for (var i:int = 0; i < vals.length; i++)
            {
                var sd:* = vals[i];
                if (!sd) continue;
                // 只认带击倒性质的动作(击飞8/9、倒地12)：普通掉血弹道一律不躲。
                if (!DodgeFilter.isKnockdownShoot(sd)) continue;
                // 口径1：必须在飞——原地落点/静态陷阱不躲(2026-10-23)。
                if (Number(sd["speedX"]) == 0 && Number(sd["speedY"]) == 0) continue;
                // 口径2：必须是整屏体量——判定带跨度≥0.8屏宽或0.8屏高(2026-10-23)。
                var rx:Number = Number(sd["rangeX"]);
                var ry:Number = Number(sd["rangeY"]);
                var rr:Number = Number(sd["rangeR"]);
                var spanX:Number = rx != 0 ? Math.abs(rx) : rr * 2;
                var spanY:Number = ry != 0 ? Math.abs(ry) : rr * 2;
                if (spanX < SCREEN_W * SIZE_RATIO && spanY < SCREEN_H * SIZE_RATIO) continue;
                var id:int = int(sd["id"]);
                if (_dodgeGaveUp[String(id)]) continue;
                if (Number(sd["lifecycle"]) <= 0 && Number(sd["showTime"]) <= 0) continue;
                if (int(sd["sendPlayerID"]) == myId) continue;      // 自己的弹道
                if (mySocial != 0 && int(sd["social"]) == mySocial) continue; // 己方阵营
                if (rx == 0 && ry == 0 && rr <= 0) continue;

                var y:Number = Number(sd["y"]);
                var x0:Number, x1:Number, yLo:Number, yHi:Number;
                if (rx == 0 && ry == 0)
                {
                    // 圆形判定(rangeR)按外接方框处理
                    x0 = Number(sd["x"]) - rr; x1 = Number(sd["x"]) + rr;
                    yLo = y - rr; yHi = y + rr;
                }
                else
                {
                    x0 = Number(sd["x"]);
                    x1 = x0 + rx * (int(sd["dir"]) < 0 ? -1 : 1);
                    yLo = Math.min(y, y - ry);
                    yHi = Math.max(y, y - ry);
                    if (x0 > x1) { var tx:Number = x0; x0 = x1; x1 = tx; }
                }
                // 预判一小段剩余弹道：把矩形沿速度方向外扩(HitTestMath.hitTest的判定带)
                var life:int = int(sd["lifecycle"]);
                if (life > 0)
                {
                    var lead:int = life < DODGE_AHEAD ? life : DODGE_AHEAD;
                    var sx:Number = Number(sd["speedX"]) * lead * (int(sd["dir"]) < 0 ? -1 : 1);
                    var sy:Number = Number(sd["speedY"]) * lead;
                    if (sx < 0) x0 += sx; else x1 += sx;
                    if (sy < 0) yLo += sy; else yHi += sy;
                }
                x0 -= DODGE_MARGIN; x1 += DODGE_MARGIN;
                yLo -= DODGE_MARGIN; yHi += DODGE_MARGIN;
                if (px < x0 || px > x1 || py < yLo || py > yHi) continue;

                var e:Object = escapeEdge(px, py, x0, x1, yLo, yHi);
                var dist:Number = Math.abs(px - Number(sd["x"])) + Math.abs(py - y);
                if (!best || dist < bestD)
                {
                    bestD = dist;
                    best = {x:e.x, y:e.y, id:id};
                }
            }
            return best;
        }

        // 4条边按到自身的距离排序，挑第一条前方不被墙挡住的作为逃逸方向。
        private function escapeEdge(px:Number, py:Number, x0:Number, x1:Number, yLo:Number, yHi:Number):Object
        {
            var cands:Array = [
                {d:px - x0, x:x0 - DODGE_ESCAPE, y:py, axis:1, dir:-1},
                {d:x1 - px, x:x1 + DODGE_ESCAPE, y:py, axis:1, dir:1},
                {d:py - yLo, x:px, y:yLo - DODGE_ESCAPE, axis:2, dir:-1},
                {d:yHi - py, x:px, y:yHi + DODGE_ESCAPE, axis:2, dir:1}
            ];
            for (var n:int = 1; n < 4; n++)
            {
                var o:Object = cands[n];
                var m:int = n - 1;
                while (m >= 0 && Number(cands[m]["d"]) > Number(o["d"]))
                { cands[m + 1] = cands[m]; m--; }
                cands[m + 1] = o;
            }
            for (var k:int = 0; k < 4; k++)
                if (!axisBlocked(px, py, int(cands[k]["axis"]), int(cands[k]["dir"])))
                    return {x:Number(cands[k]["x"]), y:Number(cands[k]["y"])};
            return {x:Number(cands[0]["x"]), y:Number(cands[0]["y"])};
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
            catch (e:Error) { blocked = false; }
            return blocked;
        }
    }
}
