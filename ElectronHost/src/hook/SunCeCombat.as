package
{
    // F1-F4 统一攻击引擎·神孙策变体（2026-10-23 用户口径，任意武魂共用；
    // 10217 与无双关羽走同一套流程，仅多"前3次I蓄力3秒"的区分）：
    //   * I 就绪（I组CD=0、蓝够）且有屏内目标 → 立即按 I；
    //   * I 空档期（CD中/蓝量不足）→ 虚拟按住 J 连段，追着锁定目标高频追打；
    //   * 只躲"在飞且判定带≥0.8屏"的整屏飞行陷阱（FlyingTrapDodge）；
    //   * 传送门：服务器推开的门或无目标时直接走，不等 I CD（2026-10-23）。
    // Boss 应对（2026-10-24）：选中目标是 Boss 时补放 L（所有武魂，I 优先）；同时按
    //   服务器 Boss 出手信号预判地面危险区并提前走出命中框（BossDodge）——真免伤。
    //   L 施放不计入 I 累计次数（"前3次蓄力"只针对 I），故单独走 castL。
    //
    // I 技能特性：全屏伤害（只需同屏命中，无需贴近或朝向）；前 3 次释放需按住
    // I 键蓄力 3 秒，之后瞬发；消耗 curCMP 蓝量，蓝量不足自动改用 J 积攒。
    // 蓄力期间不移动、不走门、不用 J 打断；被游戏吞键立即松开重按。
    public final class SunCeCombat
    {
        private static const CHARGE_HOLD_MS:int = 3000;   // 前三次蓄力时长 3 秒
        private static const CHARGE_THRESHOLD:int = 3;    // 蓄力所需累计释放次数
        private static const CAST_GAP_MS:int = 350;       // 两次按 I 的最小间隔
        private static const VERIFY_MS:int = 80;          // 按键后确认技能是否真正启动的窗口
        private static const VERIFY_FAIL_MAX:int = 20;    // 连续未生效上限（保险栓：异常版本退回原行为）
        private static const CLEAR_CD:Boolean = false;    // 撤销I无CD（2026-10-23）：I 组走自然 CD
        // 技能出手后抑制J追打的保护窗：J连段的连发按键会 killSkillAct 顶掉技能动作、
        // 且会清掉 curSkillID(=刚放的技能) 的CD/读条 → 出手后静默一会让技能放完。
        private static const J_CAST_SUPPRESS_MS:int = 900;

        private var _resolve:Function;
        private var _log:Function;
        private var _moves:Array = [];
        private var _held:int = 0;
        private var _releaseAt:int = 0;
        private var _pressedAt:int = 0;
        private var _attemptAt:int = -10000;
        private var _map:int = -1;
        private var _passId:int = 0;
        private var _lastLog:int = -10000;
        private var _iCastCount:int = 0;     // I 技能累计释放次数（决定是否需要蓄力）
        private var _cdLogAt:int = -10000;
        private var _skillCastAt:int = -10000;   // 上次按I的时间（J追打保护窗起点）
        private var _noTargetAt:int = -10000;    // 上次"无目标"诊断日志时间（限频）
        private var _buffDiagAt:int = -10000;    // 上次122902 buff诊断日志时间（限频）
        private var _trap:FlyingTrapDodge;      // 整屏飞行陷阱逃逸（判定+状态共用）
        private var _bossDodge:BossDodge;       // Boss 地面危险区逃逸（判定+状态共用）
        private var _verifySkill:* = null;    // 刚按下的技能，短窗口内确认是否真正启动
        private var _verifyCharge:Boolean = false; // 该次按下是否按蓄力计数（被吞要回退）
        private var _verifyFail:int = 0;      // 连续未生效次数（保险栓计数）

        // 2026-10-30 神君营副本（217942）顺序刷图状态机（与 GuanYuCombat 同构）：
        //   房间结构 23105中(起始)→23106中转(枢纽)→贪/怒/欲/傲/终（各自有门回23106），
        //   固定顺序 贪(23107)→怒(23110)→欲(23109)→傲(23108)→终(23111)；
        //   每房杀光怪物+捡完掉落buff后才走下一门，终房击杀最终boss等服务器通关。
        private static const CAMP_ROOMS:Array = [23107, 23110, 23109, 23108, 23111];
        private static const CAMP_SETTLE_MS:int = 3000; // 清空后等怪物掉落出现/拾取的稳定期
        private var _campIndex:int = 0;          // 当前顺序房间索引 0=贪 1=怒 2=欲 3=傲 4=终
        private var _campDeadSince:int = 0;      // 当前房间怪物清空时刻（掉落出现前不提前走门）
        public var status:String = "等待进入副本";

        public function SunCeCombat(resolve:Function, log:Function)
        {
            _resolve = resolve; _log = log;
            _trap = new FlyingTrapDodge(resolve, log);
            _bossDodge = new BossDodge(resolve, log);
        }

        public function reset():void
        {
            release(); move(0, 0);
            _map = -1; _passId = 0;
            _iCastCount = 0;
            _skillCastAt = -10000;
            _noTargetAt = -10000;
            _verifySkill = null; _verifyCharge = false; _verifyFail = 0;
            _trap.reset();
            _bossDodge.reset();
            JChainBridge.clear();
            status = "已停止按键";
        }

        public function get holding():Boolean { return _held > 0; }

        // 加载/换房只松键，不清除本次副本累计蓄力次数。
        public function suspend():void
        {
            release(); move(0, 0);
            JChainBridge.clear();
            _trap.suspend();
            _bossDodge.suspend();
        }

        public function attackAndAdvance(now:int, passId:int, serverPortal:int = -1):void
        {
            var gd:* = _resolve("data.GameData");
            var me:* = gd ? gd["me"] : null;
            if (!me || Number(me["HP"]) <= 0)
            { reset(); return; }
            var kc:* = _resolve("control.KeyControl");
            if (!kc) return;

            // 场景切换：只复位按键与时钟，不重置 _iCastCount —— "前 3 次蓄力"覆盖整个副本。
            if (_map != int(me["mapID"]))
            {
                release(); move(0, 0);
                _map = int(me["mapID"]);
                _attemptAt = -10000;
                _verifySkill = null; _verifyFail = 0; // 新房间重新确认按键生效
                // 217942 神君营：切房间清空怪物清空时刻；进起始中房(23105)视为全新一轮，重置顺序索引。
                _campDeadSince = 0;
                if (passId == 217942 && _map == 23105) _campIndex = 0;
                _log("[神孙策场景] pass=" + passId + " map=" + _map);
            }
            _passId = passId;
            // 每拍先松开J追打：蓄力/甩技能/走门/等待等所有提前返回的分支都保持释放，
            // 只有下方"I空档期追打目标"的分支会重新按住。
            JChainBridge.hold(false);

            // 2026-10-28 122902"动动停"副本（源码确认）：
            //   * 服务器经协议5526周期下发 freeze/next 时间戳（MoveToStopControll.iFreezeTstamp/
            //     iNextTstamp），[freeze,next)=动（可攻击），now<freeze 或 now>=next=停（必须停止，
            //     否则服务器上定身buff）。
            //   * 进本切图时游戏加 BUFF_LIMIT_ACTION_WHEN_MOVETOSTOP 限制buff（禁移动/攻击/技能），
            //     动画over时才移除；F3不走动画流程 → 该buff一直挂着禁所有操作（用户实测"不许动"）。
            //     时间戳可用时按动/停窗口操作，且动期持续清除该限制buff（游戏停期会重新添加）。
            if (passId == 122902)
            {
                var mt:* = _resolve("ui.movetostop.MoveToStopControll");
                var inst:* = mt ? mt["instance"] : null;
                var freeze:Number = inst ? Number(inst["iFreezeTstamp"]) : 0;
                var nextT:Number = inst ? Number(inst["iNextTstamp"]) : 0;
                var dm:* = _resolve("utils.DateManage");
                var nowSec:Number = 0;
                if (dm) { var dts:* = dm["getInstance"]()["getTime"](); if (dts) nowSec = Number(dts["time"]) / 1000; }
                var tsOk:Boolean = freeze > 0 && nextT > 0 && nowSec > 0;
                // 停窗口提前STOP_EARLY秒：服务器冻结判定比客户端时间戳早，动/停切换边缘
                // 攻击会被电（用户实测"被电了吧"），提前停避免边缘误判。
                var STOP_EARLY:Number = 1.0;
                var inStop:Boolean = tsOk && (nowSec < freeze || nowSec >= nextT - STOP_EARLY);
                // 动期：持续清除限制buff（游戏停期会重新加，动期需移除才能攻击）。
                if (tsOk && !inStop)
                {
                    var bcn:* = (me && ("buffContainer" in me)) ? me["buffContainer"] : null;
                    if (bcn && bcn["blockKeyMove"] && bcn["blockKeyMove"](-1))
                    {
                        var bctrl2:* = _resolve("control.buff.BuffControl");
                        var ccfg2:* = _resolve("cfg.constBuffByHandCFG");
                        var gdd2:* = _resolve("data.GameData");
                        if (bctrl2 && ccfg2 && gdd2)
                        {
                            var limId2:* = ccfg2["BUFF_LIMIT_ACTION_WHEN_MOVETOSTOP"];
                            if (limId2)
                            {
                                bctrl2["getInstance"]()["removeBuff"](int(gdd2["g_id"]), limId2);
                                _log("[122902] 动期解除限制buff");
                            }
                        }
                    }
                }
                // 诊断（每2秒）：动/停窗口与限制buff状态。
                if (now - _buffDiagAt >= 2000)
                {
                    _buffDiagAt = now;
                    var bc:* = (me && ("buffContainer" in me)) ? me["buffContainer"] : null;
                    _log("[122902诊断] tsOk=" + tsOk + " now=" + nowSec
                        + " freeze=" + freeze + " next=" + nextT
                        + " stop=" + inStop
                        + " blocked=" + (bc && bc["blockKeyMove"] ? String(bc["blockKeyMove"](-1)) : "-"));
                }
                // 停窗口 → 停止（避免被电/定身）。
                if (inStop)
                {
                    release(); move(0, 0);
                    JChainBridge.hold(false);
                    show("定身陷阱警戒 停窗口 停止", now);
                    return;
                }
                // 时间戳不可用：靠限制buff检测兜底。
                if (!tsOk)
                {
                    var bc0:* = (me && ("buffContainer" in me)) ? me["buffContainer"] : null;
                    if (bc0 && bc0["blockKeyMove"] && bc0["blockKeyMove"](-1))
                    {
                        release(); move(0, 0);
                        JChainBridge.hold(false);
                        show("定身陷阱警戒 限制中 停止", now);
                        return;
                    }
                }
            }

            // 释放按钮状态机：引擎松手 / 到达松手时间 / KeepDelayBuff 结束。
            var control:* = _resolve("control.player.me.SkillMeActControl")["getInstance"]();
            if (_held > 0)
            {
                // 按键生效确认：换房瞬间或被控制时，游戏会吞掉按键（state 置位但技能不启动）。
                // 技能启动会同步写入 coolTime（>0），被吞则保持 0。确认失败立即松开、
                // 恢复进房待按并解除节拍门，下一拍(~50ms)就重按，不再空等整个蓄力时长。
                if (_verifySkill && _verifyFail < VERIFY_FAIL_MAX && now - _pressedAt >= VERIFY_MS)
                {
                    var started:* = _verifySkill;
                    _verifySkill = null;
                    if (Number(started["coolTime"]) <= 0)
                    {
                        if (_verifyCharge) _iCastCount--;
                        _verifyCharge = false;
                        _attemptAt = -10000;
                        _verifyFail++;
                        release();
                        _log("[神孙策按键] 按键被游戏吞掉，松开重按 map=" + _map
                            + " 连续失败=" + _verifyFail);
                    }
                    else _verifyFail = 0;
                }
                if (_held > 0)
                {
                    if (!kc["state"][_held]) { _held = 0; _releaseAt = 0; _verifySkill = null; }
                    else if (_releaseAt > 0 && now >= _releaseAt) release();
                    else if (_releaseAt == 0 && now - _pressedAt >= 1000
                        && int(control["KeepDelayBuffKeyCode"]) != _held) release();
                }
            }
            // 蓄力期间不能走门、移动或用 J 打断。
            if (_held > 0) { move(0, 0); show("保持技能按键 key=" + _held, now); return; }

            var iKey:int = int(kc["gAttack_2Code"]) > 0 ? int(kc["gAttack_2Code"]) : 73;
            // L（默认 keyCode 76 = gAttack_4Code）：Boss 应对专用（2026-10-24，所有武魂）。
            var lKey:int = int(kc["gAttack_4Code"]) > 0 ? int(kc["gAttack_4Code"]) : 76;
            var iState:Object = getIState(control, gd, iKey);
            var iSkill:* = iState.skill;
            var iReady:Boolean = iSkill != null && isFinite(Number(iState.cd)) && Number(iState.cd) <= 0;
            if (now - _cdLogAt >= 2000)
            {
                _cdLogAt = now;
                _log("[神孙策CD] map=" + _map + " skill=" + (iSkill ? iSkill["id"] : "-")
                    + " remainingMs=" + iState.cd + " ready=" + iReady + " group=" + iState.detail);
            }
            var iAffordable:Boolean = iSkill != null && DailyCombatRules.affordable(iSkill, me);
            // 122902定身陷阱副本：只J攻击，不甩I（iCastNow恒false，走J连段）。
            var iCastNow:Boolean = iReady && iAffordable && passId != 122902;

            var targets:Array = BattleTargets.collect(_resolve, me, true);
            var target:Object = BattleTargets.nearest(targets, me,
                BattleTargets.blockedOnRoute(_resolve, me, BattleTargets.nearest(targets, me)));
            // Boss优先（与统一逻辑一致）：视野内有MonBossType=1的Boss时目标锁定为最近Boss。
            var bossTarget:Object = BattleTargets.nearestBoss(targets);
            if (bossTarget) target = bossTarget;
            var portal:Object = visiblePortal(me, passId, serverPortal, now);

            // 走位前先闪避：整屏飞行陷阱 / Boss 地面危险区逃逸优先于甩I、传送门、追目标。
            var boss:Object = _bossDodge.escapeTarget(now, me);
            var d:Object = boss != null ? boss : _trap.escapeTarget(now, me);
            if (d)
            {
                moveToPortal(me, d);
                show(boss != null ? "规避Boss攻击" : "躲避陷阱/飞行道具", now);
                return;
            }

            // [1 释放I] I组就绪、蓝够且过了350ms节拍 → 释放（全屏伤害，不贴近）。
            if (target && iCastNow && now - _attemptAt >= CAST_GAP_MS)
            {
                move(0, 0);
                faceTarget(me, target);
                castI(iKey, iSkill, now);
                return;
            }

            // [1b Boss补L] 选中目标是真Boss时补放 L（2026-10-24，所有武魂）：I 优先，
            // L 只在 I 不可用时补。同样受保护窗约束（J_CAST_SUPPRESS_MS）——刚按完技能的
            // 900ms 内再按别的技能键会 killSkillAct 顶掉技能动作；按住期间已由上方
            // "蓄力期间不动/不走门"分支挡住，这里只需补上保护窗判定。
            // 122902定身陷阱副本：跳过L，只J攻击。
            if (passId != 122902 && bossTarget && now - _skillCastAt >= J_CAST_SUPPRESS_MS)
            {
                var lSkill:* = DailyCombatRules.readySkillByCode(control, gd, me, lKey);
                if (lSkill)
                {
                    move(0, 0);
                    faceTarget(me, bossTarget);
                    castL(lKey, lSkill, now);
                    return;
                }
            }

            // 217942 神君营：清怪后先捡掉落buff（怪物死亡掉落的道具），捡完才走下一门。
            // 先判无存活怪（有怪先打），再找未拾取掉落走过去自动拾取（游戏原生 ±50/±30）。
            if (passId == 217942 && !campHasMonsters(me))
            {
                var campDrop:Object = campDropTarget(me);
                if (campDrop)
                {
                    release();
                    moveToPortal(me, {x:Number(campDrop["x"]), y:Number(campDrop["y"])});
                    show("捡取掉落 buff=" + campDrop["id"], now);
                    return;
                }
            }

            // [2 传送门] 服务器推开的门或无目标时直接走，不等 I CD（2026-10-23 用户口径）。
            if (portal && (serverPortal == int(portal.id) || !target))
            {
                release();
                moveToPortal(me, portal);
                show("传送门 → 门=" + portal.id, now);
                return;
            }

            if (!target)
            {
                move(0, 0);
                noTargetDiag(now, me, "等待怪物或下一关传送门");
                return;
            }

            // [3 I空档期] 追着锁定目标用J：虚拟按住J连段高频连击（60-140ms/刀），
            // 含"CD中"与"蓝量不足"两种空档（都用J积攒/补刀）；出手保护窗(900ms)内
            // 不按，避免连发按键顶掉刚放的技能/蓄力。
            // 距离门槛（2026-10-24 用户点破根因）：KeyMoveMeControl.key4DirectionMovePlayer
            // 在 curSkillID!=0 时只有 checkdRunFrame()（动画尾部）才放行移动，否则 return
            // 吞掉按键。J 连段让 curSkillID 几乎永远非 0 → 角色原地只普工走不动。
            // 所以出攻击半径先松开J赶路，进入半径内才连打。
            // 2026-10-28 用户实测：所有武魂J攻击都需完全贴近怪物（X/Y轴）才能命中，
            // rangeR(310)只是技能范围圈，实际攻击判定需贴近（距离114仍打不中）。
            // 贴住（X/Y轴都≤MELEE_XY）才开J连段，否则专心赶路贴住。
            var ddx:Number = Number(target.x) - Number(me["x"]);
            var ddy:Number = Number(target.y) - Number(me["y"]);
            var MELEE_XY:Number = 80;
            var inMelee:Boolean = Math.abs(ddx) <= MELEE_XY && Math.abs(ddy) <= MELEE_XY;
            var jFill:Boolean = _held == 0 && !iCastNow && inMelee
                && now - _skillCastAt >= J_CAST_SUPPRESS_MS;
            JChainBridge.hold(jFill);
            approach(me, target);
            show("追打目标=" + target.id + (jFill ? " J连段中"
                : (inMelee ? " 出手保护" : " 赶路中(J已松开)"))
                + " 距离=" + Number(target.dist).toFixed(0) + "/贴住=" + (inMelee ? "是" : "否")
                + " 偏移=" + ddx.toFixed(0) + "," + ddy.toFixed(0)
                + " CD(ms)=" + iState.cd + " I累计=" + _iCastCount, now);
        }

        private function castI(iKey:int, iSkill:*, now:int):void
        {
            var kc:* = _resolve("control.KeyControl");
            if (!kc) return;
            _attemptAt = now;
            _pressedAt = now;
            _skillCastAt = now;   // J追打保护窗从出手时刻起算
            // 前 3 次蓄力 3 秒，之后走技能配置的默认时长（多为瞬发）。
            var hold:int;
            var charge:Boolean;
            if (_iCastCount < CHARGE_THRESHOLD)
            {
                hold = CHARGE_HOLD_MS;
                charge = true;
            }
            else
            {
                hold = DailyCombatRules.holdTime(iSkill);
                charge = false;
            }
            _held = iKey;
            _releaseAt = hold < 0 ? 0 : now + hold;
            kc["doKeyDown"](iKey);
            _iCastCount++;
            _verifySkill = iSkill; _verifyCharge = charge; // 下一拍确认技能是否真正启动
            _log("[神孙策按键] key=" + iKey + " skill=" + iSkill["id"] + "(" + iSkill["name"] + ")"
                + " cool=" + iSkill["coolTime"]
                + " hold=" + hold + " 累计I=" + _iCastCount
                + " " + (charge ? "蓄力" + hold + "ms" : "瞬发") + " map=" + _map);
            show(charge ? "释放I(蓄力3s) 第" + _iCastCount + "次" : "释放I(瞬发) 第" + _iCastCount + "次", now);
        }

        // L 施放（2026-10-24 Boss 应对）：与 castI 分开——不计入 _iCastCount（那决定
        // "前3次I蓄力"），也不走蓄力验证；只借用同一套按住/松手状态机与 J 保护窗。
        private function castL(lKey:int, lSkill:*, now:int):void
        {
            var kc:* = _resolve("control.KeyControl");
            if (!kc) return;
            var hold:int = DailyCombatRules.holdTime(lSkill);
            _attemptAt = now;
            _pressedAt = now;
            _skillCastAt = now;   // J追打保护窗从出手时刻起算
            _held = lKey;
            _releaseAt = hold < 0 ? 0 : now + hold;
            kc["doKeyDown"](lKey);
            _verifySkill = lSkill; _verifyCharge = false;  // 下一拍确认按键是否生效
            _log("[神孙策按键] key=" + lKey + " skill=" + lSkill["id"] + "(" + lSkill["name"] + ")"
                + " cool=" + lSkill["coolTime"]
                + " hold=" + hold + " map=" + _map);
            show("Boss补放L 技能=" + lSkill["id"] + "(" + lSkill["name"] + ")", now);
        }

        // 限频诊断（2026-10-24）：状态卡在"等待怪物"时把阵营表与排除原因打出来，
        // 否则只能看到"没目标"却看不到为什么没目标（用户实测：站着原地不动）。
        // 每 3 秒最多一条。
        private function noTargetDiag(now:int, me:*, status:String):void
        {
            if (now - _noTargetAt >= 3000)
            {
                _noTargetAt = now;
                _log("[目标诊断] pass=" + _passId + " map=" + _map + " " + BattleTargets.noTargetReason(_resolve, me));
            }
            show(status, now);
        }

        // J 普工的攻击半径（rangeR 与 rangeX 取大者），读不到时兜底 2000（退回旧的
        // 无门槛行为）。根因同 GuanYuCombat：curSkillID!=0 时只有动画尾部才放行移动。
        // 靠近到普攻射程内；只对齐 Y 后水平推进。
        private function approach(me:*, target:Object):void
        {
            var dx:Number = Number(target.x) - Number(me["x"]);
            var dy:Number = Number(target.y) - Number(me["y"]);
            var adx:Number = Math.abs(dx), ady:Number = Math.abs(dy);
            if (adx < 40 && ady < 20) { move(0, 0); return; }
            if (ady > 20 && ady > adx * 0.4) { move(0, dy > 0 ? 1 : -1); return; }
            move(dx > 0 ? 1 : -1, 0);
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

        // 通用走到点（传送门/陷阱逃逸点共用）。
        private function moveToPortal(me:*, td:Object):void
        {
            var dx:Number = Number(td["x"]) - Number(me["x"]);
            var dy:Number = Number(td["y"]) - Number(me["y"]);
            var adx:Number = Math.abs(dx), ady:Number = Math.abs(dy);
            if (adx < 20 && ady < 16) { move(0, 0); return; }
            var kx:int = 0, ky:int = 0;
            if (ady > 6 && ady >= adx * 0.4) ky = dy > 0 ? 1 : -1;
            else if (adx > 4) kx = dx > 0 ? 1 : -1;
            else if (ady > 4) ky = dy > 0 ? 1 : -1;
            move(kx, ky);
        }

        // 一个按键对应多个技能（起手、蓄力、后续段）。不能用首个零 CD 子技能代表整键就绪。
        // 同时读取快捷栏 I 图标所用的技能及其运行时实例，保守等待整组冷却结束。
        private function getIState(control:*, gd:*, key:int):Object
        {
            var ids:* = control["getSkillArrByKeyCode"](key, false);
            var skills:Array = [], seen:Object = {}, selected:* = null;
            var quickClass:* = _resolve("control.QuickKeyControl");
            var icon:* = quickClass ? quickClass["getInstance"]()["quickKeys"]["getValue"](2) : null;
            if (icon && "coolTime" in icon)
            {
                skills.push(icon);
                selected = gd["g_skillList"]["getSkill"](int(icon["id"]));
                if (selected) skills.push(selected);
            }
            for (var i:int = 0; ids && i < ids.length; i++)
            {
                var skill:* = gd["g_skillList"]["getSkill"](int(ids[i]));
                if (!skill) continue;
                skills.push(skill);
                if (!selected && Boolean(skill["castByKey"])) selected = skill;
                var first:* = gd["g_skillList"]["getSkill"](int(skill["firstSkill"]));
                if (first) skills.push(first);
            }
            // 原“无限释放（进本直接加载）”已撤销：CLEAR_CD=false 时不清 CD，I 组走
            // 自然客户端 CD（唯一拦截点 isSkillAlowToCast 的 coolTime > 0 判定）。
            // 若将来要恢复无CD，把常量 CLEAR_CD 改回 true 重编译即可。
            if (CLEAR_CD)
            {
                for each (skill in skills) skill["coolTime"] = 0;
            }
            var cd:Number = 0, detail:Array = [];
            for each (skill in skills)
            {
                var value:Number = Number(skill["coolTime"]);
                if (!isFinite(value)) return {skill:selected, cd:NaN, detail:"invalid cooldown"};
                cd = Math.max(cd, value);
                var tag:String = skill["id"] + ":" + value;
                if (!seen[tag]) { detail.push(tag); seen[tag] = true; }
            }
            return {skill:selected, cd:selected ? cd : NaN, detail:detail.join(",")};
        }

        private function visiblePortal(me:*, passId:int, requested:int, now:int):Object
        {
            var cls:* = _resolve("control.map.MapTransportControl");
            var control:* = cls ? cls["getInstance"]() : null;
            if (!control || !control["enableSwitch"]) return null;
            var gd:* = _resolve("data.GameData");
            var pass:* = gd["g_passKeyBox"]["getValue"](passId);
            var scenes:Array = pass ? pass["sceneIds"] as Array : null;
            var index:int = scenes ? scenes.indexOf(int(me["mapID"])) : -1;
            var next:int = scenes && index >= 0 && index + 1 < scenes.length ? int(scenes[index + 1]) : -1;
            var best:Object = null;
            var distance:Number = Number.MAX_VALUE;
            // 2026-10-27 神君营副本（217942）特殊处理：房间结构非线性，多个房间可重复进入，
            // 跳过 sceneIds 线性过滤逻辑，允许进入任何可见传送门。
            // 2026-10-30 改为固定顺序刷图：不再取最近可见门（会死循环贪 23106↔23107），
            // 按 贪(23107)→怒(23110)→欲(23109)→傲(23108)→终(23111) 状态机选门。
            if (passId == 217942) return campPortal(me, control, requested, now);
            for each (var td:* in control["m_transportDatas"])
            {
                if (!td || control["isTransportHide"](int(td.id))) continue;
                if (int(td.id) == requested || int(td.id) == next) return {id:int(td.id), x:td.x, y:td.y};
                // 不主动返回已走过的房间；可见的前进门才作为兜底。
                if (scenes && scenes.indexOf(int(td.id)) >= 0 && scenes.indexOf(int(td.id)) <= index) continue;
                var d:Number = Math.abs(Number(td.x) - Number(me["x"])) + Math.abs(Number(td.y) - Number(me["y"]));
                if (d < distance) { distance = d; best = {id:int(td.id), x:td.x, y:td.y}; }
            }
            return best;
        }

        // ===== 2026-10-30 神君营副本（217942）顺序刷图状态机 =====
        //
        // 房间结构（日志51040 + 游戏源码 MapTransportControl.addTransport 双重确认）：
        //   23105 中(起始) → 门23106 → 23106 中转(枢纽) → 门23107 → 23107 贪 ...
        //   每个 贪/怒/欲/傲 房间清怪+拾取掉落buff后，经门23106 回中转，再进下一顺序房；
        //   终(23111) 击杀最终boss后等服务器5451通关信号（走现有 D_SETTLE 逻辑）。
        // 关键：`isCampPass` 旧逻辑取最近可见门，在中转房最近的是门23107(贪) → 死循环
        // 23106↔23107。这里改为按 _campIndex 固定顺序选门，且只有当前房间清空+拾取完成
        // （campRoomCleared）才走下一门。
        private function campPortal(me:*, control:*, requested:int, now:int):Object
        {
            var map:int = int(me["mapID"]);
            // 起始中房：先去中转枢纽。
            if (map == 23105) return campDoor(control, 23106, requested);
            // 中转枢纽：去当前顺序房间。
            if (map == 23106) return campDoor(control, int(CAMP_ROOMS[_campIndex]), requested);
            var idx:int = CAMP_ROOMS.indexOf(map);
            if (idx >= 0 && idx < CAMP_ROOMS.length - 1)
            {
                // 贪/怒/欲/傲：清空+拾取完成 → 推进顺序并回中转；未完成继续战斗/拾取（不选门）。
                if (campRoomCleared(me, now))
                {
                    _campIndex = idx + 1;
                    _log("[神君营] 房间=" + map + " 清空+拾取完成 → 回中转, 下一房=" + CAMP_ROOMS[_campIndex]);
                    return campDoor(control, 23106, requested);
                }
                return null;
            }
            // 终(23111) 或未知房间：不走门，交给战斗逻辑杀最终boss，等服务器通关。
            return null;
        }

        // 在可见传送门里找目标门ID；requested(服务器指令门)优先。
        private function campDoor(control:*, want:int, requested:int):Object
        {
            for each (var td:* in control["m_transportDatas"])
            {
                if (!td || control["isTransportHide"](int(td.id))) continue;
                if (int(td.id) == requested) return {id:int(td.id), x:td.x, y:td.y};
            }
            for each (td in control["m_transportDatas"])
            {
                if (!td || control["isTransportHide"](int(td.id))) continue;
                if (int(td.id) == want) return {id:int(td.id), x:td.x, y:td.y};
            }
            return null;
        }

        // 当前房间是否还有存活敌方怪物（复用 BattleTargets 阵营筛选：排除中立/场景物件/已死亡）。
        private function campHasMonsters(me:*):Boolean
        {
            var targets:Array = BattleTargets.collect(_resolve, me, false);
            for each (var t:* in targets)
            {
                if (t && t.role && Number(t.role["HP"]) > 0) return true;
            }
            return false;
        }

        // 当前房间未拾取的最近掉落道具（SceneDropItemData 有 x/y/picked）。
        private function campDropTarget(me:*):Object
        {
            var gd:* = _resolve("data.GameData");
            if (!gd || !gd["g_sceneDropItemDataList"]) return null;
            var content:* = gd["g_sceneDropItemDataList"]["content"];
            if (!content) return null;
            var best:Object = null;
            var bestDist:Number = Number.MAX_VALUE;
            for each (var d:* in content)
            {
                if (!d || d["picked"]) continue;
                var dist:Number = Math.abs(Number(d["x"]) - Number(me["x"]))
                    + Math.abs(Number(d["y"]) - Number(me["y"]));
                if (dist < bestDist) { bestDist = dist; best = d; }
            }
            return best;
        }

        // 当前房间是否已清空+拾取完成：无存活怪 + 清空稳定期已过（等怪物掉落出现）+ 无未拾取掉落。
        private function campRoomCleared(me:*, now:int):Boolean
        {
            if (campHasMonsters(me)) { _campDeadSince = 0; return false; }
            // 无存活怪：首次进入记清空时刻，过稳定期后才算可走（避免掉落尚未出现就提前走门）。
            if (_campDeadSince == 0) { _campDeadSince = now; return false; }
            if (now - _campDeadSince < CAMP_SETTLE_MS) return false;
            // 稳定期已过：还有未拾取掉落则继续等（主循环会走过去自动拾取）。
            if (campDropTarget(me)) return false;
            return true;
        }

        private function release():void
        {
            var kc:* = _resolve("control.KeyControl");
            if (kc && _held > 0) kc["doKeyUp"](_held);
            _held = 0; _releaseAt = 0;
        }

        private function move(dx:int, dy:int):void
        {
            var kc:* = _resolve("control.KeyControl");
            if (!kc) return;
            var next:Array = [];
            if (dx) next.push(int(kc[dx > 0 ? "gMoveRightCode" : "gMoveLeftCode"]));
            if (dy) next.push(int(kc[dy > 0 ? "gMoveDownCode" : "gMoveUpCode"]));
            for each (var key:int in _moves) if (next.indexOf(key) < 0) kc["doKeyUp"](key);
            for each (key in next)
                if (key > 0 && (_moves.indexOf(key) < 0 || !kc["state"][key])) kc["doKeyDown"](key);
            _moves = next;
        }

        private function show(value:String, now:int):void
        {
            if (value != status || now - _lastLog > 5000)
            { status = value; _lastLog = now; _log("[神孙策战斗] " + value); }
        }
    }
}
