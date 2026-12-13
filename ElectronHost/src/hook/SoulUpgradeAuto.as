package
{
    import flash.display.Stage;
    import flash.external.ExternalInterface;
    import flash.utils.clearInterval;
    import flash.utils.getTimer;
    import flash.utils.setInterval;

    // 一键升级出战武魂（「其他 → 其他功能 → 一键升级出战武魂」）：
    //   复刻游戏「GP升级」面板（Empowerment/base/SoulInfoView.onLevelUp）的真实逻辑：
    //   升级消耗 GameData.me.nowExp（能量），通过 net.protocol.soul.Send.sendFeedSoulId
    //   （协议 5646，writeByte 槽位 + writeInt 能量）把能量喂给出战武魂，服务器结算升级。
    //   能量为 0 时，自动使用背包里的能量晶（itemId 12029~12033、18283）补充 nowExp，
    //   与能量晶面板的「使用」按钮调用同一个 DataBackpackControl.useProp。
    //   停止条件：武魂达到 100 级，或能量用尽且没有任何能量晶可再用。
    //   注意：GP 功能（canGPLevelUp），且不能在房间内使用；50 级若被锁定需先取消锁定。
    public final class SoulUpgradeAuto
    {
        private var _resolve:Function;
        private var _log:Function;
        private var _stage:Stage;

        private var _running:Boolean = false;
        private var _tickId:int = -1;
        private var _errCount:int = 0;
        private var _status:String = "未运行";

        // 等待服务器回包：发送后 nowExp / 等级 / 当前级经验任一变化即视为成功。
        private var _waiting:Boolean = false;
        private var _waitMode:String = "feed";   // feed=升级消耗能量；energy=使用能量晶补能量
        private var _waitSince:int = 0;
        private var _lastLv:int = -1;
        private var _lastNow:int = -1;
        private var _lastSoulExp:int = -1;
        private var _stall:int = 0;

        // 能量晶道具（与 ui/backpack/EnergyUsePanel 的 m_propList 一致）
        private static const CRYSTALS:Array = [12029, 12030, 12031, 12032, 12033, 18283];

        public function SoulUpgradeAuto(resolve:Function, log:Function, stage:Stage)
        {
            _resolve = resolve;
            _log = log;
            _stage = stage;
        }

        public function get running():Boolean { return _running; }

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
            var me:* = meData();
            if (!me || int(me["maxHP"]) <= 0)
            {
                _status = "请进入游戏后再启动";
                return;
            }
            if (!Boolean(me["canGPLevelUp"]))
            {
                _status = "武魂升级是GP功能，请先开通GP";
                notify("武魂升级是GP功能，请先开通GP");
                return;
            }
            var rc:* = instance("control.room.RoomControl");
            if (rc && Boolean(rc["isInRoom"]))
            {
                _status = "房间中不能升级，请先回主城";
                notify("房间中不能使用GP升级功能");
                return;
            }
            _running = true;
            _errCount = 0;
            _stall = 0;
            _waiting = false;
            _lastLv = -1;
            _lastNow = -1;
            _lastSoulExp = -1;
            _status = "准备升级…";
            if (_tickId < 0) _tickId = setInterval(tick, 250);
            info("一键升级出战武魂 已启动（目标：100级或能量用完）");
        }

        public function stop(reason:String):void
        {
            if (_tickId >= 0) { clearInterval(_tickId); _tickId = -1; }
            _running = false;
            _waiting = false;
            _status = reason || "已停止";
            info("一键升级出战武魂 已停止：" + _status);
        }

        // ============ 主节拍 ============

        private function tick():void
        {
            if (!_running) return;
            try { tickInner(); }
            catch (e:Error) { noteError("主循环", e); }
        }

        private function noteError(tag:String, e:Error):void
        {
            _errCount++;
            _status = "运行异常[" + tag + "] " + _errCount + "：" + String(e.message || e).slice(0, 40);
            if (_errCount > 60) stop("连续异常已自动停止");
        }

        private function tickInner():void
        {
            var me:* = meData();
            if (!me) { _status = "游戏数据不可用"; return; }
            if (!Boolean(me["canGPLevelUp"])) { stop("武魂升级是GP功能，请先开通GP"); return; }

            var model:* = instance("data.soul.SoulModel");
            if (!model) { _status = "武魂数据不可用"; return; }
            var slot:int = int(me["slotID"]);
            if (slot <= 0) { stop("没有出战武魂"); return; }
            var soul:* = model["getSoul"](slot);
            if (!soul) { _status = "未找到出战武魂数据"; return; }
            var ball:* = soul["ball"];
            if (!ball) { _status = "武魂球数据不可用"; return; }

            var lv:int = int(ball["soulBallLv"]);
            var soulExp:int = int(ball["soulBallExp"]);
            var nowExp:int = int(me["nowExp"]);
            var maxExp:int = int(me["maxExp"]);

            if (lv >= 100) { stop("已满级（100级）"); return; }

            // 50 级锁定：与升级面板一致，锁定状态下无法继续升到 51 级。
            if (lv == 50 && Boolean(ball["soulLockState50"]))
            {
                stop("50级被锁定，请先在升级面板取消『锁50级』");
                return;
            }

            // 等待服务器结算
            if (_waiting)
            {
                var changed:Boolean = (_waitMode == "energy")
                    ? (nowExp != _lastNow)
                    : (lv != _lastLv || nowExp != _lastNow || soulExp != _lastSoulExp);
                if (changed)
                {
                    _waiting = false;
                    _stall = 0;
                }
                else if (getTimer() - _waitSince > 3500)
                {
                    _waiting = false;
                    _stall++;
                    if (_stall >= 3) { stop("服务器无响应，升级失败"); return; }
                }
                else
                {
                    _status = "等待结算 Lv" + lv + " 能量" + nowExp + "…";
                    return;
                }
            }

            if (nowExp > 0)
            {
                var need:int = expNeeded(model, ball, lv);
                if (need <= 0) need = 1;
                var amount:int = Math.min(need, nowExp);
                if (amount < 1) amount = 1;
                _waitMode = "feed";
                _lastLv = lv;
                _lastNow = nowExp;
                _lastSoulExp = soulExp;
                _waiting = true;
                _waitSince = getTimer();
                send(slot, amount);
                _status = "升级中 Lv" + lv + " 能量" + nowExp + " 本次+" + amount;
                return;
            }

            // 能量为 0 → 用能量晶补充
            useCrystal(maxExp, nowExp);
        }

        // 本次升级所需能量（与面板「快速升级」一致：最多 10 级，到 100 级封顶）。
        // 50 级被锁定时只升到 50 级为止，避免跨过锁定被服务器整包拒绝。
        private function expNeeded(model:*, ball:*, lv:int):int
        {
            try
            {
                var box:* = model["getLevelKeyBox"]();
                if (!box) return 0;
                var levels:int = Math.min(10, 100 - lv);
                var locked50:Boolean = false;
                try { locked50 = Boolean(ball["soulLockState50"]); } catch (eL:Error) { locked50 = false; }
                if (locked50 && lv < 50) levels = Math.min(levels, 50 - lv);
                if (levels < 1) levels = 1;
                var sum:int = 0;
                for (var i:int = 1; i <= levels; i++)
                {
                    var data:* = box["getValue"](lv + i);
                    if (!data) data = box["getValue"](lv);
                    if (!data) break;
                    var target:int = int(data["exp"]);
                    if (int(ball["soulRebirth"]) > 0) target = int(data["rebirthExp"]);
                    sum += int(model["travelerExp"](ball, target));
                }
                return sum - int(ball["soulBallExp"]);
            }
            catch (e:Error) { return 0; }
            return 0;
        }

        private function useCrystal(maxExp:int, nowExp:int):void
        {
            var dbc:* = instance("control.data.DataBackpackControl");
            if (!dbc) { stop("背包数据不可用"); return; }
            var capacity:int = maxExp - nowExp;
            if (capacity <= 0) capacity = 1;

            // 优先用「不超过剩余容量」的最大能量晶（减少溢出浪费），否则用最小的那颗。
            var bestId:int = 0;
            var bestVal:int = 0;
            var smallId:int = 0;
            var smallVal:int = int.MAX_VALUE;
            for (var i:int = 0; i < CRYSTALS.length; i++)
            {
                var id:int = int(CRYSTALS[i]);
                var cnt:int = 0;
                try { cnt = int(dbc["getCountBySubType"](id)); } catch (e1:Error) { cnt = 0; }
                if (cnt <= 0) continue;
                var val:int = crystalValue(dbc, id);
                if (val <= 0) val = 1000;
                if (val <= capacity && val > bestVal) { bestVal = val; bestId = id; }
                if (val < smallVal) { smallVal = val; smallId = id; }
            }
            if (bestId == 0) { bestId = smallId; bestVal = smallVal; }
            if (bestId == 0) { stop("能量已用完，且没有能量晶可再用"); return; }

            var prop:* = null;
            try { prop = dbc["getPropDataBySubType"](bestId); } catch (e2:Error) { prop = null; }
            if (!prop) { stop("能量晶数据不可用"); return; }

            _waitMode = "energy";
            _lastNow = nowExp;
            _waiting = true;
            _waitSince = getTimer();
            try { dbc["useProp"](prop); }
            catch (e3:Error) { noteError("使用能量晶", e3); _waiting = false; return; }
            _status = "能量不足，使用能量晶 +" + bestVal;
        }

        // 从道具描述第 3 个数字取能量值（与 EnergyItemRenderer.addOrUpdateIcon 一致，150→5000）。
        private function crystalValue(dbc:*, id:int):int
        {
            try
            {
                var prop:* = dbc["getPropDataBySubType"](id);
                if (!prop) return 0;
                var ds:* = prop["descString"];
                var s:String = (ds is Array) ? String(ds[0]) : String(ds);
                var arr:Array = s.split(",");
                if (arr.length >= 3)
                {
                    var v:int = int(arr[2]);
                    if (v == 150) v = 5000;
                    if (v > 0) return v;
                }
            }
            catch (e:Error) { }
            return 0;
        }

        private function send(slot:int, amount:int):void
        {
            var snd:* = cls("net.protocol.soul.Send");
            if (snd)
            {
                try { snd["sendFeedSoulId"](slot, amount); return; }
                catch (e:Error) { noteError("发送升级", e); }
            }
            // 兜底：sj_soulPalace 的 LearnSkillSend（同协议 5646）
            var ls:* = cls("net.LearnSkillSend");
            if (ls)
            {
                try { ls["sendFeedSoulId"](slot, amount); }
                catch (e2:Error) { noteError("发送升级2", e2); }
            }
        }

        // ============ 工具 ============

        private function meData():*
        {
            var gd:* = cls("data.GameData");
            return gd ? gd["me"] : null;
        }

        private function notify(msg:String):void
        {
            try { ExternalInterface.call("mytNotify", msg); } catch (e:Error) { }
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
            if (_log != null) _log("[一键升级] " + msg);
        }
    }
}
