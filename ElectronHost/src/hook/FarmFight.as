package
{
    import flash.display.Stage;
    import flash.utils.clearInterval;
    import flash.utils.getTimer;
    import flash.utils.setInterval;

    // F1/F2/F3/F4 共用驱动器；已注册武魂交给 SoulCombatRegistry，其余保留通用逻辑。
    //
    // 异步感知：技能CD / 怪物位置 / 传送门 三路各自独立节奏刷新，互不阻塞；
    // 单一仲裁：每一拍按固定优先级只挑一个动作执行
    //     释放技能 > 传送门 > 攻击怪物 > 躲避攻击 > 跟踪怪物
    //
    // 行为约定：
    //   CD好   → 找最近的（不同阵营可打死的怪或障碍物）贴近一点 → 按 I
    //            技能需要长按的长按，不需要的瞬间触发
    //   CD中   → 不贴脸，保持约 1/3 屏的距离上下摆动躲避攻击
    //   被围殴 → 怪物数达到阈值时改走任意安全位，避免被连招致死
    //   没怪   → 有传送门就直接传送进下一关
    public class FarmFight
    {
        public static const ACT_NONE:int = 0;
        public static const ACT_CAST:int = 1;
        public static const ACT_PORTAL:int = 2;
        public static const ACT_ATTACK:int = 3;
        public static const ACT_DODGE:int = 4;
        public static const ACT_TRACK:int = 5;
        public static const ACT_NAME:Array =
            ["待机", "释放技能", "传送门", "攻击怪物", "躲避攻击", "跟踪怪物"];

        private static const DRIVE_MS:int = 50;     // 自驱动节拍（键位/松手必须快）
        private static const WATCHDOG_MS:int = 1200; // 没人续命就自动松手，防止面板期乱按键
        private static const SENSE_MS:int = 80;      // 怪物位置感知
        private static const SKILL_MS:int = 40;      // 技能CD / 长按状态
        private static const PORTAL_MS:int = 200;    // 传送门坐标
        private static const CAST_GAP_MS:int = 350;  // 两次按I的最小间隔
        private static const HOLD_MAX_MS:int = 4000; // 引擎自动松手的兜底超时

        private static const CAST_Y:Number = 70;     // 判定进射程的纵向容差
        private static const MOB_LIMIT:int = 4;      // 视野内怪物数 ≥ 此值 → 找安全位
        private static const MOB_RADIUS:Number = 280;
        private static const MOB_Y:Number = 95;
        private static const DODGE_MIN:Number = 130; // 1/3屏距离带的下限
        private static const DODGE_MAX:Number = 470; // 上限

        private var _resolve:Function;
        private var _log:Function;
        private var _stage:Stage;

        private var _timer:int = -1;
        private var _lastKick:int = -10000;
        private var _senseAt:int = 0;
        private var _skillAt:int = 0;
        private var _portalAt:int = 0;

        private var _targets:Array = [];
        private var _nearest:Object = null;
        private var _mobCount:int = 0;
        private var _threatened:Boolean = false;

        private var _portalId:int = -1;
        private var _portalFromServer:Boolean = false;
        private var _portalPos:Object = null;

        private var _iKey:int = 73;
        private var _skill:* = null;
        private var _ready:Boolean = false;
        private var _held:int = 0;
        private var _releaseAt:int = 0;
        private var _pressedAt:int = 0;
        private var _attemptAt:int = -10000;

        private var _moves:Array = [];
        private var _side:int = 1;
        private var _swayAt:int = 0;
        private var _fleeUntil:int = 0;

        private var _action:int = ACT_NONE;
        private var _actionAt:int = 0;
        private var _status:String = "待机";
        private var _lastStatus:String = "";
        private var _logAt:int = -10000;
        private var _castCount:int = 0;
        private var _soulCombat:Object;
        private var _soulID:int = 0;
        private var _passOverride:int = 0;
        private var _combatMap:int = -1;

        // CD 中同时补 J 普攻（默认关：按设计 CD 期间只做走位躲避）
        public var useJDuringCD:Boolean = false;

        public function FarmFight(resolve:Function, log:Function, stage:Stage)
        {
            _resolve = resolve;
            _log = log;
            _stage = stage;
        }

        // ===== 对外状态 =====
        public function get status():String { return _status; }
        public function get action():int { return _action; }
        public function get charging():Boolean { return _soulCombat ? Boolean(_soulCombat.holding) : _held > 0; }
        public function get holding():Boolean { return charging; }
        public function get nearest():Object { return _nearest; }
        public function get mobCount():int { return _mobCount; }
        public function get castCount():int { return _castCount; }

        public function get usesSoulStrategy():Boolean
        {
            var gd:* = _resolve("data.GameData");
            return gd && gd["me"] && SoulCombatRegistry.supports(int(gd["me"]["soulID"]));
        }

        // F3 与 F1/F2/F4 共用同一个 50ms 驱动器及武魂策略表。
        public function attackAndAdvance(now:int, passId:int, serverPortal:int = -1):void
        {
            _passOverride = passId;
            kick(now, serverPortal, serverPortal >= 0);
        }

        public function suspend():void { halt(); }

        // 793 换房通知：立即松键、清除旧门，保留 50ms 驱动，不等业务脚本下一次续命。
        public function roomChanged():void
        {
            if (_soulCombat) _soulCombat.suspend();
            releaseCast(); move(0, 0);
            _portalId = -1; _portalFromServer = false; _portalPos = null;
        }

        // F2/F3/F1 各自的 tick 每 ≤500ms 调一次续命；停手 1.2 秒后本核心自动松键停机。
        public function kick(now:int, portalId:int, fromServer:Boolean):void
        {
            _portalId = portalId;
            _portalFromServer = fromServer;
            _lastKick = now;
            if (_timer < 0)
            {
                _senseAt = 0;
                _skillAt = 0;
                _portalAt = 0;
                _timer = setInterval(driveTick, DRIVE_MS);
            }
        }

        public function reset():void
        {
            halt();
            if (_soulCombat) _soulCombat.reset();
            _soulCombat = null; _soulID = 0; _passOverride = 0; _combatMap = -1;
            _targets = [];
            _nearest = null;
            _mobCount = 0;
            _threatened = false;
            _portalId = -1;
            _portalFromServer = false;
            _portalPos = null;
            _action = ACT_NONE;
            _status = "待机";
            _castCount = 0;
        }

        public function halt():void
        {
            if (_timer >= 0) clearInterval(_timer);
            _timer = -1;
            if (_soulCombat) _soulCombat.suspend();
            releaseCast();
            move(0, 0);
        }

        // 让位给别的控制器（F11 开启 AI 托管时调用）：立刻松键停机，只保留状态展示。
        public function standby(status:String = "AI托管战斗"):void
        {
            var wasActive:Boolean = _action != ACT_NONE || _timer >= 0;
            halt();
            _action = ACT_NONE;
            if (_status != status)
            {
                _status = status;
                _lastStatus = "";
            }
            if (wasActive && _log != null) _log("[刷图核心] 本地离线让位 → " + status);
        }

        // 立刻刷新目标（Hook 的 tmNearestMonster 会调它）
        public function refreshTargets():void
        {
            senseTargets();
        }

        // ===== 自驱动主循环 =====
        private function driveTick():void
        {
            var now:int = getTimer();
            if (now - _lastKick > WATCHDOG_MS) { halt(); return; }
            try
            {
                var gd:* = _resolve("data.GameData");
                var me:* = gd ? gd["me"] : null;
                var soul:int = me ? int(me["soulID"]) : 0;
                if (soul != _soulID)
                {
                    if (_soulCombat) _soulCombat.reset();
                    releaseCast(); move(0, 0);
                    _soulID = soul;
                    _soulCombat = SoulCombatRegistry.create(soul, _resolve, _log);
                    _combatMap = -1;
                    if (_soulCombat && _log != null)
                        _log("[刷图武魂策略] version=soul-combat-v6 soul=" + soul + " driveMs=" + DRIVE_MS);
                }
                if (_soulCombat)
                {
                    var map:int = int(me["mapID"]);
                    if (_combatMap != map)
                    {
                        if (_combatMap >= 0) { _portalId = -1; _portalFromServer = false; }
                        _combatMap = map;
                    }
                    var loading:* = _resolve("ui.loading.FightLoadingControl");
                    if (loading && !loading["getInstance"]()["checkLoadingComplete"]())
                    {
                        // 进房后按键死区：资源已加载完，加载条仍停留 1 秒再淡出，
                        // 期间 KeyControl 直接吞掉所有按键。快进 refresh 跳过停留与淡出。
                        var flc:* = loading["getInstance"]();
                        for (var fi:int = 0; fi < 12; fi++) flc["refresh"](200);
                        if (flc["checkLoadingComplete"]())
                        {
                            _log("[刷图核心] 加载条快进关闭 → 按键封锁解除");
                        }
                        _soulCombat.suspend();
                        _status = "等待场景加载";
                        return;
                    }
                    var pc:* = _resolve("control.pass.PassControl");
                    var pass:* = pc ? pc["getInstance"]()["cachePassData"] : null;
                    var passId:int = _passOverride > 0 ? _passOverride : (pass ? int(pass["id"]) : 0);
                    _soulCombat.attackAndAdvance(now, passId, _portalFromServer ? _portalId : -1);
                    _status = String(_soulCombat.status);
                    _action = _soulCombat.holding ? ACT_CAST : ACT_TRACK;
                    if (now - _senseAt >= SENSE_MS) { _senseAt = now; senseTargets(); }
                    return;
                }
                if (now - _senseAt >= SENSE_MS) { _senseAt = now; senseTargets(); }
                if (now - _skillAt >= SKILL_MS) { _skillAt = now; senseSkill(now); }
                if (now - _portalAt >= PORTAL_MS) { _portalAt = now; sensePortal(); }
                if (_held > 0) senseSkill(now);   // 松手超时必须每拍处理
                act(now);
            }
            catch (err:Error)
            {
                if (_log != null) _log("[刷图核心] 异常 " + err.message);
            }
        }

        // ===== 感知 1：怪物位置（含不同阵营的障碍物） =====
        private function senseTargets():void
        {
            var gd:* = _resolve("data.GameData");
            var me:* = gd ? gd["me"] : null;
            if (!me)
            {
                _targets = [];
                _nearest = null;
                _mobCount = 0;
                _threatened = false;
                return;
            }
            // BattleTargets 走 HitTestCampManage 的敌营地图 + 中立可破坏物，
            // 不同阵营可打死的（怪/玩家/障碍）都在里面。
            _targets = BattleTargets.collect(_resolve, me);
            _nearest = BattleTargets.nearest(_targets, me);
            _nearest = BattleTargets.nearest(_targets, me,
                BattleTargets.blockedOnRoute(_resolve, me, _nearest));
            _mobCount = 0;
            for (var i:int = 0; i < _targets.length; i++)
            {
                var item:Object = _targets[i];
                if (Math.abs(Number(item.x) - Number(me["x"])) < MOB_RADIUS
                    && Math.abs(Number(item.y) - Number(me["y"])) < MOB_Y) _mobCount++;
            }
            _threatened = threatScan(me);
        }

        // ===== 感知 2：技能 CD / 长按状态 =====
        private function senseSkill(now:int):void
        {
            var kc:* = _resolve("control.KeyControl");
            if (!kc) return;
            if (_held > 0)
            {
                var st:* = kc["state"];
                if (st && !st[_held]) { _held = 0; _releaseAt = 0; }
                else if (_releaseAt > 0 && now >= _releaseAt) releaseCast();
                else if (now - _pressedAt > HOLD_MAX_MS) releaseCast();
                else { _status = "保持I技能"; return; }
            }
            var gd:* = _resolve("data.GameData");
            var sc:* = _resolve("control.player.me.SkillMeActControl");
            var me:* = gd ? gd["me"] : null;
            if (!gd || !sc || !me) { _ready = false; return; }
            _iKey = int(kc["gAttack_2Code"]);
            if (_iKey <= 0) _iKey = 73;
            var control:* = sc["getInstance"]();
            var ids:* = control ? control["getSkillArrByKeyCode"](_iKey, false) : null;
            _skill = null;
            for (var i:int = 0; ids && i < ids.length; i++)
            {
                var cand:* = gd["g_skillList"]["getSkill"](int(ids[i]));
                if (cand && cand["castByKey"]) { _skill = cand; break; }
                if (!_skill && cand) _skill = cand;
            }
            var active:Boolean = _skill != null && skillActive(_skill, me);
            _ready = _skill != null && !active
                && Number(_skill["coolTime"]) <= 0
                && DailyCombatRules.affordable(_skill, me);
        }

        // ===== 感知 3：传送门坐标 =====
        private function sensePortal():void
        {
            if (_portalId < 0) { _portalPos = null; return; }
            try
            {
                var mtc:* = _resolve("control.map.MapTransportControl");
                var inst:* = mtc ? mtc["getInstance"]() : null;
                var datas:* = inst ? inst["m_transportDatas"] : null;
                var td:* = datas ? datas[_portalId] : null;
                if (td && Number(td["x"]) > 0)
                {
                    if (inst["isTransportHide"] && Boolean(inst["isTransportHide"](_portalId)))
                        _portalPos = null;
                    else _portalPos = td;
                }
                else _portalPos = null;
            }
            catch (err:Error) { _portalPos = null; }
        }

        // ===== 优先级仲裁 =====
        private function act(now:int):void
        {
            var gd:* = _resolve("data.GameData");
            var me:* = gd ? gd["me"] : null;
            if (!me || !(Number(me["HP"]) > 0))
            {
                releaseCast();
                move(0, 0);
                setAction(ACT_NONE, "无角色/已阵亡", now);
                return;
            }
            if (_portalPos == null && _portalId >= 0) sensePortal();
            var portalReady:Boolean = _portalId >= 0 && _portalPos != null;
            var t:Object = _nearest;

            // [2 传送门] 关卡清完服务器推的门：取消蓄力，先过去
            if (portalReady && _portalFromServer)
            {
                if (_held > 0) releaseCast();
                moveToPortal(me, _portalPos);
                setAction(ACT_PORTAL, "传送门(关卡清完)", now);
                return;
            }
            // [1 释放技能] 正在长按中
            if (_held > 0)
            {
                move(0, 0);
                setAction(ACT_CAST, "保持I技能", now);
                return;
            }
            // [2 传送门] 没有怪但有门 → 松开蓄力直接传送
            if (portalReady && !t)
            {
                if (_held > 0) releaseCast();
                moveToPortal(me, _portalPos);
                setAction(ACT_PORTAL, "传送门(无怪)", now);
                return;
            }
            if (!t)
            {
                move(0, 0);
                setAction(ACT_NONE, "没有目标", now);
                return;
            }

            var dx:Number = Number(t.x) - Number(me["x"]);
            var dy:Number = Number(t.y) - Number(me["y"]);
            var dist:Number = Math.sqrt(dx * dx + dy * dy);
            var far:Number = screenW() * 0.6;
            var inRange:Boolean = reachable(me, t.role, _skill) && Math.abs(dy) <= CAST_Y;

            // [1 释放技能] CD 好且够得着 → 贴住原地施放
            if (_ready && inRange)
            {
                move(0, 0);
                faceTarget(me, t);
                pressCast(now);
                setAction(ACT_CAST, "释放I技能", now);
                return;
            }
            // [3 攻击怪物] CD 好但没进射程 → 稍微贴近一点
            if (_ready && dist <= far)
            {
                approach(me, t, 0);
                setAction(ACT_ATTACK, "接敌→进射程", now);
                return;
            }
            // [4 躲避攻击] 被围殴 / 正有攻击飞来 → 换个安全位，别被连招致死
            if (_mobCount >= MOB_LIMIT || _threatened)
            {
                safeSpot(me);
                setAction(ACT_DODGE, _mobCount >= MOB_LIMIT
                    ? "被围(" + _mobCount + "只)→找安全位" : "躲避攻击", now);
                if (useJDuringCD && dist < 150) tapJ(now);
                return;
            }
            // [5 跟踪怪物] 够不着 → 先过去
            if (dist > far)
            {
                approach(me, t, far);
                setAction(ACT_TRACK, "跟踪怪物", now);
                return;
            }
            // [4 躲避攻击] CD 中：保持约 1/3 屏距离，别太近也别太远
            dodgeBand(now, me, t);
            setAction(ACT_DODGE, "CD走位(1/3屏)", now);
            if (useJDuringCD && dist < 150) tapJ(now);
        }

        private function setAction(value:int, note:String, now:int):void
        {
            if (value != _action) _actionAt = now;
            _action = value;
            _status = ACT_NAME[value] + " · " + note;
            if (note != _lastStatus || now - _logAt > 5000)
            {
                _lastStatus = note;
                _logAt = now;
                if (_log != null) _log("[刷图核心] " + ACT_NAME[value] + " " + note);
            }
        }

        // ===== 动作：释放技能（长按 / 瞬发） =====
        private function pressCast(now:int):void
        {
            if (_held > 0 || !_skill) return;
            if (now - _attemptAt < CAST_GAP_MS) return;
            var kc:* = _resolve("control.KeyControl");
            if (!kc) return;
            _attemptAt = now;
            // holdTime 已经区分：-1=引擎自动松手（长按），>250=按给定时长长按，其余=瞬间触发
            var hold:int = DailyCombatRules.holdTime(_skill);
            _held = _iKey;
            _pressedAt = now;
            _releaseAt = hold < 0 ? 0 : now + hold;
            kc["doKeyDown"](_iKey);
            _castCount++;
            if (_log != null && _castCount <= 9999)
                _log("[刷图核心] 按I id=" + int(_skill["id"]) + (hold < 0
                    ? " 长按(引擎松手)" : (hold > 250 ? " 长按" + hold + "ms" : " 瞬发" + hold + "ms"))
                    + " 第" + _castCount + "次");
        }

        private function releaseCast():void
        {
            if (_held <= 0) return;
            var kc:* = _resolve("control.KeyControl");
            if (kc) kc["doKeyUp"](_held);
            _held = 0;
            _releaseAt = 0;
        }

        private function tapJ(now:int):void
        {
            var kc:* = _resolve("control.KeyControl");
            if (!kc) return;
            var j:int = int(kc["gAttack_Code"]);
            if (j <= 0) j = 74;
            if (now - _attemptAt < 400) return;
            _attemptAt = now;
            kc["doKeyDown"](j);
            kc["doKeyUp"](j);
        }

        // ===== 动作：攻击怪物 / 跟踪怪物 =====
        private function approach(me:*, t:Object, stopDist:Number):void
        {
            var dx:Number = Number(t.x) - Number(me["x"]);
            var dy:Number = Number(t.y) - Number(me["y"]);
            var dist:Number = Math.sqrt(dx * dx + dy * dy);
            if (dist <= stopDist && Math.abs(dy) <= CAST_Y) { move(0, 0); return; }
            var offsetY:Number = 0;
            var chain:Array = chainOf(_skill);
            for (var i:int = 0; i < chain.length; i++)
            {
                if (int(chain[i]["hitTestMethod"]) == 1 && Number(chain[i]["rangeX"]) > 0)
                {
                    offsetY = Number(chain[i]["y"]) + Number(chain[i]["rangeY"]) / 2;
                    break;
                }
            }
            // 测试框中心 = 目标Y + 偏移（源自 testSkillCube）
            var align:Number = Number(t.y) + offsetY - Number(me["y"]);
            if (Math.abs(align) > 12) move(0, align > 0 ? 1 : -1);
            else move(dx > 0 ? 1 : -1, 0);
        }

        private function faceTarget(me:*, t:Object):void
        {
            var face:int = Number(t.x) >= Number(me["x"]) ? 1 : -1;
            if (int(me["panelDir"]) == face) return;
            var kc:* = _resolve("control.KeyControl");
            if (!kc) return;
            var turn:int = int(kc[face > 0 ? "gMoveRightCode" : "gMoveLeftCode"]);
            kc["doKeyDown"](turn);
            var mover:* = _resolve("control.player.me.KeyMoveMeControl");
            if (mover) mover["getInstance"]()["key4DirectionMovePlayer"](turn);
            kc["doKeyUp"](turn);
        }

        // ===== 动作：躲避攻击（1/3 屏距离带 + 弹道闪避） =====
        private function dodgeBand(now:int, me:*, t:Object):void
        {
            var shot:Array = dodgeShot(me);
            if (shot) { move(shot[0], shot[1]); return; }
            var want:Number = dodgeDist();
            var dx:Number = Number(t.x) - Number(me["x"]);
            var adx:Number = Math.abs(dx);
            if (adx < want * 0.7) { move(dx > 0 ? -1 : 1, 0); return; }   // 太近 → 后撤
            if (adx > want * 1.35) { move(dx > 0 ? 1 : -1, 0); return; }  // 太远 → 缩短
            var dy:Number = Number(t.y) - Number(me["y"]);
            if (Math.abs(dy) > 30) { move(0, dy > 0 ? 1 : -1); return; }  // 先对齐Y
            if (now >= _swayAt) { _swayAt = now + 300; _side = -_side; }  // 上下摆动
            move(0, _side);
        }

        // ===== 动作：被围 → 随便找一个安全位 =====
        private function safeSpot(me:*):void
        {
            var now:int = getTimer();
            if (now < _fleeUntil) return;    // 正在往安全位跑，不中途改向
            _fleeUntil = now + 450;
            var px:Number = Number(me["x"]), py:Number = Number(me["y"]);
            var dirs:Array = [[-1, 0], [1, 0], [0, -1], [0, 1], [-1, -1], [1, -1], [-1, 1], [1, 1]];
            var best:Array = null;
            var bestScore:Number = Number.POSITIVE_INFINITY;
            for (var i:int = 0; i < dirs.length; i++)
            {
                var tx:Number = px + Number(dirs[i][0]) * 175;
                var ty:Number = py + Number(dirs[i][1]) * 120;
                if (!canMove(me, tx, ty)) continue;
                var score:Number = 0;
                for (var j:int = 0; j < _targets.length; j++)
                {
                    var e:Object = _targets[j];
                    var ex:Number = Number(e.x) - tx;
                    var ey:Number = Number(e.y) - ty;
                    var gap:Number = Math.sqrt(ex * ex + ey * ey) + 60;
                    score += 10000 / (gap * gap);
                }
                if (score < bestScore) { bestScore = score; best = dirs[i]; }
            }
            if (best) move(int(best[0]), int(best[1]));
            else move(0, 0);
        }

        // ===== 动作：传送门 =====
        private function moveToPortal(me:*, td:Object):void
        {
            var dx:Number = Number(td["x"]) - Number(me["x"]);
            var dy:Number = Number(td["y"]) - Number(me["y"]);
            var adx:Number = Math.abs(dx), ady:Number = Math.abs(dy);
            // 很近就松手，等自动踏上传送格（继续微调会过冲来回横跳）
            if (adx < 20 && ady < 16) { move(0, 0); return; }
            var kx:int = 0, ky:int = 0;
            if (ady > 6 && ady >= adx * 0.4) ky = dy > 0 ? 1 : -1;
            else if (adx > 4) kx = dx > 0 ? 1 : -1;
            else if (ady > 4) ky = dy > 0 ? 1 : -1;
            move(kx, ky);
        }

        // ===== 键位输出（唯一出口，避免多处同时抢方向键） =====
        private function move(dx:int, dy:int):void
        {
            var kc:* = _resolve("control.KeyControl");
            if (!kc) return;
            var next:Array = [];
            if (dx) next.push(int(kc[dx > 0 ? "gMoveRightCode" : "gMoveLeftCode"]));
            if (dy) next.push(int(kc[dy > 0 ? "gMoveDownCode" : "gMoveUpCode"]));
            var gd:* = _resolve("data.GameData");
            var me:* = gd ? gd["me"] : null;
            if (me && (dx || dy))
            {
                var cls:* = _resolve("control.map.MapGridControl");
                var grid:* = cls ? cls["getInstance"]() : null;
                if (grid && grid["m_mapGridBtd"]
                    && !grid["checkCanMove"](Number(me["x"]) + dx * 22, Number(me["y"]) + dy * 18))
                {
                    next = [];   // 前面是可打烂的障碍 → 当怪物打，不要硬顶
                }
            }
            for (var i:int = 0; i < _moves.length; i++)
                if (next.indexOf(_moves[i]) < 0) kc["doKeyUp"](_moves[i]);
            for (i = 0; i < next.length; i++)
                if (next[i] > 0 && (_moves.indexOf(next[i]) < 0 || !kc["state"][next[i]]))
                    kc["doKeyDown"](next[i]);
            _moves = next;
        }

        private function canMove(me:*, tx:Number, ty:Number):Boolean
        {
            var ok:Boolean = true;
            try
            {
                var cls:* = _resolve("control.map.MapGridControl");
                var grid:* = cls ? cls["getInstance"]() : null;
                if (grid && grid["m_mapGridBtd"])
                {
                    var steps:int = 4;
                    var px:Number = Number(me["x"]), py:Number = Number(me["y"]);
                    for (var i:int = 1; i <= steps; i++)
                    {
                        var step:Number = i / steps;
                        if (!grid["checkCanMove"](px + (tx - px) * step, py + (ty - py) * step))
                        {
                            ok = false;
                            break;
                        }
                    }
                }
            }
            catch (err:Error) { ok = true; }
            return ok;
        }

        // ===== 距离 / 屏幕 =====
        private function screenW():Number
        {
            try
            {
                if (_stage && _stage.stageWidth > 0) return Number(_stage.stageWidth);
                if (_stage && _stage.stage && _stage.stage.stageWidth > 0)
                    return Number(_stage.stage.stageWidth);
            }
            catch (err:Error) { }
            return 960;
        }

        private function dodgeDist():Number
        {
            var d:Number = screenW() / 3;
            if (d < DODGE_MIN) d = DODGE_MIN;
            if (d > DODGE_MAX) d = DODGE_MAX;
            return d;
        }

        // ===== 技能链 / 命中判定 =====
        private function chainOf(skill:*):Array
        {
            var gd:* = _resolve("data.GameData");
            var result:Array = [];
            if (!skill || !gd) return result;
            var pending:Array = [skill];
            var seen:Object = {};
            while (pending.length && result.length < 24)
            {
                var item:* = pending.shift();
                if (!item || seen[int(item["id"])]) continue;
                seen[int(item["id"])] = true;
                result.push(item);
                var next:* = item["nextSkill"];
                for (var i:int = 0; next && i < next.length; i++)
                    if (int(next[i]) > 0 && gd["g_skillAll"])
                        pending.push(gd["g_skillAll"]["getSkill"](int(next[i])));
                if (int(item["completeAutoSkill"]) > 0 && gd["g_skillAll"])
                    pending.push(gd["g_skillAll"]["getSkill"](int(item["completeAutoSkill"])));
            }
            return result;
        }

        private function skillActive(skill:*, me:*):Boolean
        {
            if (!skill) return false;
            try
            {
                var cls:* = _resolve("control.skill.SkillActControl");
                var act:* = cls ? cls["getInstance"]()["getActSkill"](int(me["id"])) : null;
                if (!act || act["complete"] || !act["skillData"]) return false;
                var chain:Array = chainOf(skill);
                for (var i:int = 0; i < chain.length; i++)
                    if (int(chain[i]["id"]) == int(act["skillData"]["id"])) return true;
            }
            catch (err:Error) { }
            return false;
        }

        private function reachable(me:*, target:*, skill:*):Boolean
        {
            if (!me || !target) return false;
            var cls:* = _resolve("control.skill.SkillHitTestControl");
            var chain:Array = chainOf(skill);
            var geometry:Boolean = false;
            for (var i:int = 0; i < chain.length; i++)
            {
                var item:* = chain[i];
                if (int(item["hitTestMethod"]) != 1 && int(item["hitTestMethod"]) != 2) continue;
                if (Number(item["rangeX"]) == 0 && Number(item["rangeR"]) == 0) continue;
                geometry = true;
                if (cls && cls["getInstance"]()["skillHitTest"](me, target, item)) return true;
                var dx:Number = Math.abs(Number(target["x"]) - Number(me["x"]));
                var dy:Number = Math.abs(Number(target["y"]) - Number(me["y"]));
                if (int(item["hitTestMethod"]) == 2
                    && dx * dx + dy * dy < Number(item["rangeR"]) * Number(item["rangeR"]) * .7) return true;
                if (int(item["hitTestMethod"]) == 1
                    && dx < Math.abs(Number(item["x"]) + Number(item["rangeX"])) - 12
                    && dy < Math.max(12, Math.abs(Number(item["rangeY"])) / 2 - 5)) return true;
            }
            return !geometry && Math.abs(Number(target["x"]) - Number(me["x"])) < 100
                && Math.abs(Number(target["y"]) - Number(me["y"])) < 30;
        }

        // ===== 威胁判定（敌方起手 + 弹道） =====
        private function threatScan(me:*):Boolean
        {
            var close:int = 0;
            for (var i:int = 0; i < _targets.length; i++)
            {
                var role:* = _targets[i].role;
                if (Math.abs(Number(role["x"]) - Number(me["x"])) < 180
                    && Math.abs(Number(role["y"]) - Number(me["y"])) < 65)
                {
                    close++;
                    if (int(role["curSkillID"]) > 0 || close >= 3) return true;
                }
            }
            return dodgeShot(me) != null;
        }

        // 返回该闪的方向 [dx,dy]，没有威胁返回 null
        private function dodgeShot(me:*):Array
        {
            var best:Array = null;
            var bestGap:Number = 260;
            try
            {
                var gd:* = _resolve("data.GameData");
                var shots:* = gd && gd["g_shootList"] ? gd["g_shootList"]["getValues"]() : [];
                for (var i:int = 0; i < shots.length; i++)
                {
                    var shot:* = shots[i];
                    // 只躲带击倒性质的弹道(击飞8/9、倒地12)，普通弹道不值得摆动
                    if (!DodgeFilter.isKnockdownShoot(shot)) continue;
                    if (int(shot["social"]) == 0 || int(shot["social"]) == int(me["social"])) continue;
                    if (Number(shot["showDelayTime"]) > 0) continue;
                    if (Math.abs(Number(shot["h"]) - Number(me["h"])) > Math.max(50, Number(shot["rangeZ"]))) continue;
                    if (Number(shot["speedX"]) != 0)
                    {
                        for (var dt1:int = 0; dt1 <= 250; dt1 += 100)
                        {
                            if (Math.abs(Number(shot["x"]) + Number(shot["speedX"]) * int(shot["dir"]) * dt1
                                - Number(me["x"])) > Math.max(60, Math.abs(Number(shot["rangeX"])) * 2)) break;
                            var gapY:Number = Math.abs(Number(shot["y"]) - Number(me["y"]));
                            if (gapY < bestGap)
                            {
                                bestGap = gapY;
                                best = [0, Number(shot["y"]) < Number(me["y"]) ? 1 : -1];
                            }
                            break;
                        }
                    }
                    else if (Number(shot["speedY"]) != 0)
                    {
                        for (var dt2:int = 0; dt2 <= 250; dt2 += 100)
                        {
                            if (Math.abs(Number(shot["y"]) + Number(shot["speedY"]) * dt2
                                - Number(me["y"])) > Math.max(60, Math.abs(Number(shot["rangeY"])) * 2)) break;
                            var gapX:Number = Math.abs(Number(shot["x"]) - Number(me["x"]));
                            if (gapX < bestGap)
                            {
                                bestGap = gapX;
                                best = [Number(shot["x"]) < Number(me["x"]) ? 1 : -1, 0];
                            }
                            break;
                        }
                    }
                }
            }
            catch (err:Error) { best = null; }
            return best;
        }
    }
}
