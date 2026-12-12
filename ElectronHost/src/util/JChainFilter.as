package
{
    import flash.utils.getTimer;

    // J键（普通攻击）高速连击辅助 v3 ——“去前后摇、极限攻击频率”（2026-10-21 源码逐条验证后重写）。
    //
    // 源码时序模型（全部已验证）：
    //  一次普攻施法 = prepare -> release -> complete 三状态机，每个环节都是纯时间倒数，
    //  不绑动画帧：
    //  - 前摇①读条：StateSkillPrepareMe 用 skillData.prepareTime 倒数（:56），
    //    prepareTime<=0 直接 complete、不锁键、不发服务器消息（:36-40）。
    //    本地玩家走 StateSkillPrepareMe，不等服务器（SkillAct:72-74）。
    //  - 前摇②动作帧：出招闸门只看 me.stiff（keyDownToCastSkill:2380），
    //    而 PlayerData.stiff 有 setter（PlayerData:700），可在按键同帧强写 true 过闸；
    //    每帧渲染会从动作帧重新镜像覆盖（Player.as:1785），所以只能按键同帧使用。
    //  - 伤害结算：StateSkillRelease 构造时捕获 hitDelay（:60），refresh 里
    //    m_hitTestDelay -= dt 到点即 dispatch startHistest 结算伤害（:121-128）——
    //    时间制而非帧制，把 hitDelay 清 0 后出招第一帧就结算，后面的动画帧全是
    //    可安全切除的纯后摇。
    //  - 后摇/顿帧：命中后 hitStop 写 me.pauseTime（SkillAct:116）冻结角色（Player:1470）；
    //    小值清 0 提前恢复（大值 9999 是冰冻类 buff 的冻结，绝不动）。
    //  - 技能CD：act() 瞬间 changeSkillCoolDown 把 coolTime 写成 ceil(cool)（:115,135），
    //    之后 skillCoolTimeRefur 每帧递减（SkillActControl:912）；闸门 isSkillAlowToCast:841
    //    只查 coolTime>0。施法后把连招链技能 coolTime 清 0 即可无缝下一段。
    //  - 动作替换：新施法 killSkillAct 无条件顶掉当前动作（SkillActControl:308）。
    //
    // v3 的做法（按键辅助，Ctrl+F1 总开关【默认关闭】，仍以玩家输入为意图开关）：
    //  - 开关：Hook 监听 Ctrl+F1 → toggleEnabled()；关闭期间 noteKeyDown 不记意图、
    //    tick 直接返回（2026-10-21 用户要求：删 Ctrl+F7 探查功能，J 辅助改 Ctrl+F1 开启）。
    //    关闭瞬间 restoreNative() 把改过的频率字段/重击动作/攻击位移全量写回原值——
    //    只停连发不清还原的话，技能数据里全是0，普攻频率回不到原生（用户实测）。
    //  - 开启后只在玩家【物理按住攻击键】或【最近一次点按被吞（欠按下，600ms 内）】时
    //    工作；挂机脚本（F1~F6 与 F11 AI 托管）运行时自动暂停。
    //  - 每 tick 清四样：连招链技能（J 键技能盒 + 当前释放技能）的 coolTime/prepareTime/
    //    hitDelay/hitStop 置 0（hitStop=重击段命中给自己写的顿帧 SkillAct:116，"每4下
    //    卡一拍"的元凶）；me.pauseTime 中 <=1500ms 的自身顿帧清 0（含远程子弹顿帧，
    //    见"远程后摇"条）；me.hasMiss 清 false（失手锁150ms，同见该条）。
    //  - 远程武魂后摇处理（2026-10-21 追加，用户实测"一些武魂比如远程的后摇还在"）：
    //    远程专属两条施放卡顿路径——① 射击失手：SkiilShootDamageDelayTimer:87 打
    //    HAS_MISS → SkillAct:110 置 me.hasMiss=true → stiff 门要求"当前动作播放满
    //    150ms"（PlayerData:681 framePassTime 分支）→ 连击被压到~150-200ms一拍、
    //    动作尾巴整个露出=后摇（近战几乎不丢招所以无感）；② 子弹命中顿帧：子弹
    //    数据的 hitStop 由 SkillActBullet:306-320 直接写进 m_sender.pauseTime，
    //    scrub 清不到子弹数据 → 旧上限300ms拦不住 → 提到1500ms。hasMiss 全游戏
    //    唯一读取处就是 stiff 分支，按住J期间清掉=纯提速、无其它副作用。
    //  - 重击段提速（2026-10-21 追加；用户先要求去掉"每4下一重击"，删段可行但又要求
    //    "第4下要保留、像前三下一样取消前后摇直接释放、重击伤害不丢"）：
    //    识别规则四条（并集）：A. 9位id末位=连击位次（killSkillAct:743
    //    comboSkillIndex = id%10），末位4视为第4段；B. "原始 hitStop 显著最高"
    //    兜底；C. J盒下标>=3（第4、5、6…下）全部直接认定（盒序=选招遍历序；
    //    A/B 对部分武魂不成立——远程武魂 id 短、带控制普攻重击顿帧未必突出，
    //    用户实测重击位次因武魂而异：第4、5、6下都有；前3下保持原动作）；
    //    D. 实测出招次序观察：会话内第4个及以后才出现的不同 curSkillID 判重击
    //    （2026-10-21 追加，用户实测扩展后"看着没生效"——覆盖盒序够不着的前排
    //    重击与不走盒的 act 驱动段 getCastSkillData:1388）。诊断日志：切盒打
    //    [J连段] J盒=ids、每个新出招id打 [J连段] 出招#N次=ID 便于核对次序。
    //    识别后不删（链保留4段），只把它的 attackActions 整体换成轻击段动作
    //    （出招动作 = attackActions[段]，StateSkillRelease:196）→ 重击以轻击动画
    //    直接释放，伤害/技能 id 不变。换装时打日志
    //    [J连段] 重击段已换轻击动作技能=ID 便于核对。
    //  - 取消攻击位移（用户实测攻击时角色带位移）：连招链技能的
    //    attackMoveLens[段][0..2]（x/y/h 轴）每拍清 0 → startDuring 只对非0轴建
    //    位移 Tween（StateSkillRelease:298-300），0 = 原地出刀；索引3是"攻击换位"
    //    标志位不动。仅按 J 期间生效，走路移动不受影响。
    //    【远程/突进技保护 2026-10-21】下列技能的位移是必经路径（Tween 目标点是
    //    落点 newPos 而非"当前+Lens"），清了会让人物到不了服务器校验的落点 →
    //    实测远程武魂人物直接消失，跳过不清：type 8/15/17（:407-413）、
    //    frontKeyCode 尾键 7/11/12（index0 :416-423）、isMoveTween（:245-255）、
    //    任一段 Lens[3] 带换位标志的。
    //  - 武魂/形态切换自动清缓存：动作参照 _lightAct、重击判定 _heavyIds 等
    //    跨武魂复用会拿上一个武魂的动作 id 给当前武魂换装 → 动画失效人物异常，
    //    故按 soulID 变化清动作相关三项、J盒成员变化（变身/重建盒）同样清三项；
    //    _origStop（原始hitStop事实记忆）跨切武魂永久保留——不保留的话切回来时
    //    字段早被清成0，识别规则全灭 → 第4下重击又变慢（实测）。
    //  - 出手节拍自适应帧率：gap = max(60, min(上帧间隔,100)+40) ms —— 保证上一刀伤害
    //    （出招后 <=1 帧结算）先落地再切下一刀，帧率骤降时自动放慢，绝不吞自己的伤害。
    //  - 每次出边沿前同帧强写 me.stiff=true 过前摇闸；state[J] 为 true 时先 doKeyUp
    //    再 doKeyDown，与玩家重按同一条路（doKeyDown->QuickKeyControl->
    //    keyDownToCastSkill），受击/CD/MP 闸门仍由游戏裁决，被吞则下个节拍重试。
    //  - 结果：按住 J 时每刀周期 ≈ 73~140ms（约 7~13 刀/秒），远快于原动画节奏；
    //    动画会因连续顶替而抽搐，伤害是真实结算的。
    //
    // 诚实边界：
    //  - 伤害、命中判定几何都由游戏本地计算，本模块不改伤害数值，只改时序。
    //  - 攻速上限受帧率与节拍下限约束；受击硬直期间出招仍会被游戏拒绝（自动重试）。
    //  - 施法消息 sendSkillCMD 是单向发送，连发约 7~13 条/秒，服务器若有限速校验
    //    可能有风险，由使用者自担。
    public class JChainFilter
    {
        private static const SWALLOW_CHECK:int = 70;   // 按下/边沿后判定“是否被吞”的观察窗(ms)
        private static const TAP_LATCH:int = 600;      // 点按被吞后仍补发的时限(ms)
        private static const MAX_GAP:int = 140;        // 节拍上限(帧率骤降时的安全余量)
        private static const MIN_GAP:int = 60;         // 节拍下限(ms)
        private static const MAX_OWED:int = 2;         // 欠按下上限
        private static const HITSTOP_MAX:int = 3000;   // 自身顿帧清到<=1500ms。远程子弹的顿帧来自
                                                       // 子弹数据（SkillActBullet:306-320 把子弹hitStop
                                                       // 写进 m_sender.pauseTime，scrub 清不到子弹数据），
                                                       // >300 会卡住施放、露出后摇 → 提到1500；
                                                       // >1500（长眩晕）与9999（buff冻结）仍不动。

        private var _resolve:Function;
        private var _log:Function;
        private var _paused:Function;
        private var _enabled:Boolean = false;      // Ctrl+F1 总开关（默认关闭）
        private var _origFields:Object = {};       // 技能id → {ct,pt,hd,hs} 首见原值（关开关还原频率）
        private var _origActs:Object = {};         // 技能id → attackActions 原值拷贝（关开关还原换装）
        private var _origLens:Object = {};         // "id_段" → [sid,段,x,y,h] 原位移（关开关还原位移）
        private var _phys:Object = {};
        private var _virt:Boolean = false;           // 挂机脚本虚拟按住（F3战斗策略驱动，见 setVirtualHold）
        private var _lastPhysDown:int = -1000000;
        private var _lastPhysDownStiff:Boolean = true; // 按下瞬间的 stiff 快照
        private var _checkedPhysDown:int = -1000000;
        private var _owed:int = 0;
        private var _owedAt:int = -1000000;
        private var _edgeAt:int = -1000000;
        private var _edgePending:Boolean = false;
        private var _edgePendingAt:int = 0;
        private var _edges:int = 0;
        private var _wasPaused:Boolean = false;
        private var _prevNow:int = -1;
        private var _lastDt:int = 40;
        private var _origStop:Object = {};          // 技能id → 首次见到时的原始 hitStop（识别重击用）
        private var _heavyIds:Object = {};          // 已判定为重击段的技能id（换轻击动作，不删）
        private var _dressedLogged:Object = {};     // 换装日志只打一次
        private var _lightAct:int = 0;              // 轻击动作参照（重击段换成它）
        private var _lastSoul:int = -1;             // 上一拍的武魂id（切武魂清缓存用）
        private var _boxSig:String = null;          // 上一拍的J盒成员签名（变身/重建盒清缓存用）
        private var _pressSeen:Object = {};         // 本会话已见过的出招id（观察次序用）
        private var _pressKeep:int = 0;             // 已见过的不同出招数（前3=前三下不换装）
        private var _pressFirst:int = 0;            // 观察到的第1刀（盒参照失效时的兜底）

        public function JChainFilter(resolve:Function, log:Function = null, paused:Function = null)
        {
            _resolve = resolve;
            _log = log;
            _paused = paused;
        }

        // HUD 显示用：当前是否开启。
        public function get isEnabled():Boolean
        {
            return _enabled;
        }

        // Ctrl+F1 总开关（默认关闭）：开→接管连击节奏；关→立即恢复玩家原生手感：
        // 清掉欠按下/待发边沿防开关瞬间补刀，并 restoreNative() 把被我们改过的
        // 频率字段/重击动作/攻击位移全量写回原值（只停连发不清还原的话，技能数据
        // 里全是0，普攻频率回不到原生——用户实测）。返回开启后的状态。
        public function toggleEnabled():Boolean
        {
            _enabled = !_enabled;
            if (!_enabled)
            {
                _virt = false;   // 关总开关连虚拟按住一并失效（防止F3残留状态）
                _owed = 0;
                _edgePending = false;
                restoreNative();
            }
            if (_log != null)
            {
                _log(_enabled ? "[J连段] 已开启（Ctrl+F1）：按住J高速连击"
                              : "[J连段] 已关闭（Ctrl+F1）：恢复原生按键");
            }
            return _enabled;
        }

        // 关闭开关时把辅助改过的一切写回原值：频率四件套（冷却/前摇/首帧/顿帧）、
        // 被换装的重击动作、被取消的攻击位移——保证"关 = 纯原生手感"。
        // me.pauseTime/hasMiss 是瞬态运行字段，游戏自己会恢复，无需写回。
        // 写回后清空记忆；再次开启时 scrub 重新首见、重新记录当前（=原生）值。
        private function restoreNative():void
        {
            var gd:* = null;
            try { gd = _resolve("data.GameData"); } catch (eRgd:Error) { gd = null; }
            var sl:* = null;
            try { sl = gd != null ? gd["g_skillList"] : null; } catch (eRsl:Error) { sl = null; }
            if (sl == null) return;
            var id:* = null;
            var f:* = null;
            var sk:* = null;
            var rec:Array = null;
            var lens:* = null;
            var one:* = null;
            var sid:int = 0;
            var si:int = 0;
            for (id in _origFields)
            {
                sk = null;
                try { sk = sl["getSkill"](int(id)); } catch (eRf0:Error) { sk = null; }
                if (sk == null) continue;
                try
                {
                    f = _origFields[id];
                    sk["coolTime"] = f.ct;
                    sk["prepareTime"] = f.pt;
                    sk["hitDelay"] = f.hd;
                    sk["hitStop"] = f.hs;
                }
                catch (eRf:Error) {}
            }
            for (id in _origActs)
            {
                sk = null;
                try { sk = sl["getSkill"](int(id)); } catch (eRa0:Error) { sk = null; }
                if (sk == null) continue;
                try { sk["attackActions"] = (_origActs[id] as Array).slice(); } catch (eRa:Error) {}
            }
            for (id in _origLens)
            {
                rec = _origLens[id];
                sid = int(rec[0]);
                si = int(rec[1]);
                sk = null;
                try { sk = sl["getSkill"](sid); } catch (eRl0:Error) { sk = null; }
                if (sk == null) continue;
                lens = null;
                try { lens = sk["attackMoveLens"]; } catch (eRl1:Error) { lens = null; }
                if (lens == null || !(lens is Array) || si < 0 || si >= (lens as Array).length) continue;
                one = null;
                try { one = (lens as Array)[si]; } catch (eRl2:Error) { one = null; }
                if (one == null || !(one is Array)) continue;
                try
                {
                    (one as Array)[0] = rec[2];
                    if ((one as Array).length > 1) (one as Array)[1] = rec[3];
                    if ((one as Array).length > 2) (one as Array)[2] = rec[4];
                }
                catch (eRl3:Error) {}
            }
            _origFields = {};
            _origActs = {};
            _origLens = {};
        }

        // 物理按下转发（Hook 的 KEY_DOWN 监听）；now 可注入时间（测试用）。
        public function noteKeyDown(key:int, now:int = -1):void
        {
            _phys[key] = true;
            if (key != attackKey()) return;
            if (!_enabled) return;      // Ctrl+F1 关闭期间：只记物理状态，不记施法意图
            if (now < 0) now = getTimer();
            _lastPhysDown = now;
            _lastPhysDownStiff = meStiff();
        }

        // 物理松开转发：无条件清除，即使带修饰键释放也要清，防止物理状态卡死。
        public function noteKeyUp(key:int):void
        {
            delete _phys[key];
        }

        // 窗口失焦时清掉全部物理按住状态：Flash 不会为失焦期间松开的键派发 KEY_UP，
        // _phys 会残留 → 重新聚焦后连击会误以为玩家仍按住而无限连发。
        // 只清物理记录，虚拟按住（_virt）由挂机脚本自己管理，不受影响。
        public function clearPhysical():void
        {
            _phys = {};
        }

        // 虚拟按住（F3战斗策略驱动，经 JChainBridge）：开启期间等同玩家物理按住攻击键。
        // 不写 _phys，物理按键状态完全不受影响；连击节奏/清CD/节拍走物理按住同一条路。
        // 战斗策略甩技能/走门/停止前必须先关掉——连发的J按键会 killSkillAct 顶掉技能动作。
        public function setVirtualHold(on:Boolean):void
        {
            _virt = on;
        }

        // 当前虚拟按住状态（测试/HUD）。
        public function get virtualHolding():Boolean
        {
            return _virt;
        }

        // 合成边沿次数（测试/统计）。
        public function get edgeCount():int
        {
            return _edges;
        }

        // 当前欠按下（测试）。
        public function get owedCount():int
        {
            return _owed;
        }

        // 每 40ms 由 Hook 调用；now<0 时取系统时钟（测试传固定值）。
        public function tick(now:int = -1):void
        {
            if (now < 0) now = getTimer();
            if (!_enabled) return;      // Ctrl+F1 关闭期间完全不动作（也不打暂停日志）
            var isPaused:Boolean = false;
            if (_paused != null)
            {
                try { isPaused = Boolean(_paused()); } catch (ePaused:Error) { isPaused = false; }
            }
            if (isPaused != _wasPaused)
            {
                _wasPaused = isPaused;
                if (_log != null)
                {
                    _log(isPaused ? "[J连段] 挂机脚本运行中，辅助已暂停"
                                  : "[J连段] 挂机脚本结束，辅助已恢复");
                }
            }
            if (isPaused) return;
            if (_prevNow > 0 && now > _prevNow)
            {
                _lastDt = now - _prevNow;
                if (_lastDt > 500) _lastDt = 500;
            }
            _prevNow = now;
            var jKey:int = attackKey();
            var held:Boolean = _phys[jKey] == true || _virt;
            if (!held && (_owed <= 0 || now - _owedAt > TAP_LATCH))
            {
                _owed = 0;                 // 意图过期：彻底静默
                return;
            }
            // 虚拟按住（挂机脚本驱动）不要求窗口激活，物理按住仍要求——见 contextAllows。
            if (!contextAllows(_virt)) return;
            var gd:* = null;
            try { gd = _resolve("data.GameData"); } catch (eGd:Error) { gd = null; }
            var me:* = null;
            try { me = gd != null ? gd["me"] : null; } catch (eMe:Error) { me = null; }
            if (me == null || Number(me["HP"]) <= 0) return;
            var stiff:Boolean = false;
            try { stiff = Boolean(me["stiff"]); } catch (eStiff:Error) { stiff = true; }

            // 1) 清三样：连招链 CD/读条/伤害延迟 + 小命中顿帧（狂暴时序的基础）。
            scrubAttackTimers(gd, kcResolve(), me);

            // 2) 复查刚发生的物理按下：按下瞬间在前摇（必吞）或 70ms 后仍硬直 → 被吞，记欠。
            if (_lastPhysDown > _checkedPhysDown && now - _lastPhysDown >= SWALLOW_CHECK)
            {
                _checkedPhysDown = _lastPhysDown;
                if (!_lastPhysDownStiff || stiff)
                {
                    if (_owed < MAX_OWED) _owed++;
                    _owedAt = now;
                }
                else
                {
                    _owed = 0;             // 出招成功，旧账一笔勾销
                }
            }
            // 3) 复查合成边沿：仍硬直说明补发也被吞（受击等），继续欠着下拍重试。
            if (_edgePending && now - _edgePendingAt >= SWALLOW_CHECK)
            {
                _edgePending = false;
                if (stiff && _owed < MAX_OWED)
                {
                    _owed++;
                    _owedAt = now;
                }
            }
            // 4) 出手：有攻击意图、无挂起边沿、节拍到了。不再等 stiff —— 同帧强写过闸。
            if (!held && _owed <= 0) return;
            if (_edgePending) return;
            var need:int = (_lastDt > MAX_GAP - 40 ? MAX_GAP - 40 : _lastDt) + 40;
            var gap:int = need > MIN_GAP ? need : MIN_GAP;
            if (now - _edgeAt < gap) return;
            var kc:* = kcResolve();
            if (kc == null) return;
            try { me["stiff"] = true; } catch (eForce:Error) {}
            try
            {
                if (kc["state"] != null && Boolean(kc["state"][jKey])) kc["doKeyUp"](jKey);
                kc["doKeyDown"](jKey);
            }
            catch (eEdge:Error) { return; }
            if (!held && _owed > 0) _owed--;
            _edgeAt = now;
            _edgePending = true;
            _edgePendingAt = now;
            _edges++;
        }

        // 把 J 连招链技能的 CD/读条/伤害延迟清零，并清掉小的命中顿帧。
        // 只动 J 键技能盒与当前释放技能，不影响 I/U/L 等其它技能（挂机脚本不受干扰）。
        private function scrubAttackTimers(gd:*, kc:*, me:*):void
        {
            // 武魂切换 → 清掉跨武魂缓存（动作参照/重击判定/原始顿帧）。不清的话，
            // 会拿上一个武魂的动作 id 给当前武魂换装 → 动画失效、人物渲染异常
            //（实测远程武魂人物直接消失）。
            var soul:int = -1;
            try { soul = int(me["soulID"]); } catch (eSoul:Error) { soul = -1; }
            if (soul != _lastSoul)
            {
                // _origStop 不清：技能id全局唯一，原始hitStop是"事实记忆"——切走后
                // 各段字段已被我们清成0，切回来再记就只能记到0（原值只记>0，等于
                // 识别规则失效 → 实测切回武魂后第4下重击识别不出来、没被提速）。
                _lastSoul = soul;
                _heavyIds = {};
                _dressedLogged = {};
                _lightAct = 0;
                _pressSeen = {};
                _pressKeep = 0;
                _pressFirst = 0;
            }
            var ids:Array = [];
            var cur:int = 0;
            try { cur = int(me["curSkillID"]); } catch (eCur:Error) { cur = 0; }
            // 2026-10-24 诊断：跟踪第4段回环时的 curSkillID 和 pauseTime
            if (cur > 0 && _pressKeep >= 4 && _log != null)
            {
                var pt2:Number = 0;
                try { pt2 = Number(me["pauseTime"]); } catch (ePt3:Error) {}
                _log("[J连段诊断] 第4段期间 curSkillID=" + cur + " pauseTime=" + pt2);
            }
            if (cur > 0) ids.push(cur);
            var box:* = null;
            var arr:* = null;
            try { box = gd["g_skillKeyBox"]; arr = box["getValue"](int(kc["gAttack_boxid"])); }
            catch (eBox:Error) { arr = null; }
            // J盒成员变化（变身/换图重建盒）→ 重击判定与动作参照重来（原始hitStop记忆保留）。
            if (arr != null)
            {
                var sig:String = "";
                var si:int = 0;
                while (si < arr.length)
                {
                    sig += int(arr[si]) + ",";
                    si++;
                }
                if (sig != _boxSig)
                {
                    _boxSig = sig;
                    _heavyIds = {};
                    _dressedLogged = {};
                    _lightAct = 0;
                    _pressSeen = {};
                    _pressKeep = 0;
                    _pressFirst = 0;
                    if (_log != null) _log("[J连段] J盒=" + sig);
                }
                // 观察实测出招次序（与盒序无关）：curSkillID 每变一次=出了新的一刀。
                // 本会话最先出现的3个不同id=前三下保持原动作；第4个及以后才出现的
                // 不同id → 判为重击位次（第4/5/6…下）换装。覆盖两类盒序规则够不着的
                // 情况：重击在盒前排（选招门让它第5/6下才出）、以及不走盒的 act 驱动
                // 段（getCastSkillData:1388 curSkillCtrlAct 分支返回的 id 不在盒里）。
                if (cur > 0 && _pressSeen[cur] == undefined)
                {
                    _pressSeen[cur] = true;
                    _pressKeep++;
                    if (_pressFirst <= 0) _pressFirst = cur;
                    if (_pressKeep > 3) _heavyIds[cur] = true;
                    if (_log != null) _log("[J连段] 出招#" + _pressKeep + "次=" + cur);
                }
            }
            if (arr != null)
            {
                var i:int = 0;
                while (i < arr.length)
                {
                    ids.push(int(arr[i]));
                    i++;
                }
            }
            var seen:Object = {};
            var j:int = 0;
            while (j < ids.length)
            {
                var sid:int = ids[j];
                j++;
                if (sid <= 0 || seen[sid]) continue;
                seen[sid] = true;
                var sk:* = null;
                try { sk = gd["g_skillList"]["getSkill"](sid); } catch (eSk:Error) { sk = null; }
                if (sk == null) continue;
                // 先记录原始 hitStop（只记第一次见到的真值，之后被我们清成 0 也不覆盖）。
                try
                {
                    var stopVal:Number = Number(sk["hitStop"]);
                    if (!isNaN(stopVal) && stopVal > 0 && _origStop[sid] == undefined)
                    {
                        _origStop[sid] = stopVal;
                    }
                }
                catch (eStop0:Error) {}
                // 【还原记忆·频率】首见该技能时记全量快照（冷却/前摇/首帧/顿帧），
                // Ctrl+F1 关闭时 restoreNative() 写回——被我们清过0的字段不还原的
                // 话，技能数据里全是0，普攻频率回不到原生（用户实测"频率没还原"）。
                if (_origFields[sid] == undefined)
                {
                    var ofc:Number = 0;
                    var ofp:Number = 0;
                    var ofh:Number = 0;
                    var ofs:Number = 0;
                    try { ofc = Number(sk["coolTime"]); if (isNaN(ofc)) ofc = 0; } catch (eOf1:Error) {}
                    try { ofp = Number(sk["prepareTime"]); if (isNaN(ofp)) ofp = 0; } catch (eOf2:Error) {}
                    try { ofh = Number(sk["hitDelay"]); if (isNaN(ofh)) ofh = 0; } catch (eOf3:Error) {}
                    try { ofs = Number(sk["hitStop"]); if (isNaN(ofs)) ofs = 0; } catch (eOf4:Error) {}
                    _origFields[sid] = {ct:ofc, pt:ofp, hd:ofh, hs:ofs};
                }
                try { sk["coolTime"] = 0; } catch (eCd:Error) {}
                try { sk["prepareTime"] = 0; } catch (ePrep:Error) {}
                try { sk["hitDelay"] = 0; } catch (eHit:Error) {}
                // 重击段命中时会给自己写 pauseTime=hitStop 造成自身顿帧（SkillAct:116）
                // → 源头清零。只清 J 连招链自己技能的；怪物打我们的眩晕/冻结走别的路径。
                try { sk["hitStop"] = 0; } catch (eStop:Error) {}
                // 攻击位移取消：attackMoveLens[段][0..2]（x/y/h）清 0 → startDuring 只对
                // 非0轴建位移 Tween（StateSkillRelease:298-300），0 = 原地出刀。
                // 索引3是"攻击换位"标志位，不动。仅按 J 期间生效，走路不受影响。
                // 【远程/突进技保护】下面这些技能的位移是"必经路径"，绝不能清——
                // 它们的 Tween 目标点是落点 newPos 而不是"当前位置+Lens"
                //（type 8/15/17 :407-413；frontKeyCode 尾键 7/11/12 的 index0 :416-423），
                // 清了 Lens → Tween 不建 → 人物到不了服务器校验的落点 → 人物直接消失
                //（实测远程武魂中招）。isMoveTween 出招时会重算 Lens（:245-255），
                // Lens[3] 带换位标志的走的是另一套翻位移流程——都跳过。
                var skipMove:Boolean = false;
                try
                {
                    var tp:int = int(sk["type"]);
                    if (tp == 8 || tp == 15 || tp == 17) skipMove = true;
                    if (Boolean(sk["isMoveTween"])) skipMove = true;
                    var fkc:* = sk["frontKeyCode"];
                    if (fkc != null && (fkc is Array) && (fkc as Array).length > 0)
                    {
                        var fkl:int = int((fkc as Array)[(fkc as Array).length - 1]);
                        if (fkl == 7 || fkl == 11 || fkl == 12) skipMove = true;
                    }
                }
                catch (eType:Error) {}
                if (!skipMove)
                {
                    try
                    {
                        var lens:* = sk["attackMoveLens"];
                        if (lens != null && (lens is Array))
                        {
                            // 预扫描：任一段的 Lens[3] 带换位标志 → 整个技能跳过
                            var fi:int = 0;
                            while (fi < (lens as Array).length)
                            {
                                var fe:* = (lens as Array)[fi];
                                if (fe != null && (fe is Array) && (fe as Array).length > 3
                                    && int((fe as Array)[3]) != 0) skipMove = true;
                                fi++;
                            }
                            if (!skipMove)
                            {
                                var li:int = 0;
                                while (li < (lens as Array).length)
                                {
                                    var one:* = (lens as Array)[li];
                                    if (one != null && (one is Array))
                                    {
                                        // 【还原记忆·位移】首清前记原值，关闭开关时写回
                                        if ((one as Array).length > 0)
                                        {
                                            var lkey:String = sid + "_" + li;
                                            if (_origLens[lkey] == undefined)
                                            {
                                                var l1:int = (one as Array).length > 1 ? int((one as Array)[1]) : 0;
                                                var l2:int = (one as Array).length > 2 ? int((one as Array)[2]) : 0;
                                                _origLens[lkey] = [sid, li, int((one as Array)[0]), l1, l2];
                                            }
                                        }
                                        var ax:int = 0;
                                        while (ax < (one as Array).length)
                                        {
                                            (one as Array)[ax] = 0;
                                            ax++;
                                        }
                                    }
                                    li++;
                                }
                            }
                        }
                    }
                    catch (eLens:Error) {}
                }
            }
            // 重击段换轻击动作（不从盒里删，保留重击伤害）。
            if (arr != null) dressHeavySegment(gd, arr);
            // 【远程后摇元凶①】射击类伤害判定失手（SkiilShootDamageDelayTimer:87 打
            // HAS_MISS → SkillAct:110 置 me.hasMiss=true）会让 stiff 门要求"当前动作
            // 播放满150ms"（PlayerData:681 的 framePassTime>150 分支）→ 连击被压到
            // ~150-200ms一拍，动作尾巴整个露出来=后摇；近战几乎不丢招所以无感。
            // hasMiss 全游戏唯一读取处就是这个 stiff 分支 → 按住J期间清掉=纯提速，
            // 失手判定/伤害流程本身不受影响。
            try { me["hasMiss"] = false; } catch (eMiss:Error) {}
            var pt:Number = 0;
            try { pt = Number(me["pauseTime"]); } catch (ePt:Error) { pt = 0; }
            if (pt > 0 && pt <= HITSTOP_MAX)
            {
                try { me["pauseTime"] = 0; } catch (ePt2:Error) {}
                if (_log != null && pt >= 200) _log("[J连段诊断] 清pauseTime=" + pt + "ms");
            }
        }

        // 重击段"换装"（保留技能本身，只换动作）：
        // 识别规则（满足其一即视为重击段）——
        //  A. 位置规则：9位连招段的末位就是连击位次（killSkillAct:743
        //     comboSkillIndex = id % 10），末位 4 = 第4段（重击）。
        //  B. 顿帧规则：原始 hitStop 显著高于同盒其它段（>=250ms 且比第二高者多>=50ms）
        //     ——只认"最重的那一个"，避免误伤。
        //  C. 盒序规则（2026-10-21 补；切武魂实测→扩展到任意位次）：J盒数组
        //     顺序就是选招遍历序（getCastSkillData 按数组序取第一个可出的），
        //     下标>=3（第4、5、6…下）全部直接认定——重击位次因武魂而异
        //     （实测有第4下的，也有第5/6下的"带控制普攻"，且这类顿帧未必突出、
        //     规则B不一定中；远程武魂 id 短则规则A也不中）。前3下不动。
        // 出招动作 = attackActions[段]（StateSkillRelease:196/211），把重击段的
        // attackActions 整体换成轻击段的动作（长度保持原样——段索引并行访问
        // attackActions/attackMoveTimes，长度不匹配会越界）→ 重击以轻击动画直接
        // 释放，伤害仍是重击的。换过一次后每拍校验，游戏重建技能数据会自动再换。
        private function dressHeavySegment(gd:*, arr:Array):void
        {
            var id:* = null;
            var n:int = 0;
            var s:Number = 0;
            var ci:int = 0;
            var max1:Number = -1;
            var max2:Number = -1;
            var maxId:int = 0;
            var lightId:int = 0;
            var targets:Array = null;
            var hk:* = null;
            var hkn:int = 0;
            for each (id in arr)
            {
                n = int(id);
                if (n >= 10000000 && n % 10 == 4) _heavyIds[n] = true;
            }
            // 规则C：盒下标>=3（第4、5、6…下）全部认定——重击位次因武魂而异
            //（用户实测：有第4下的，也有第5/6下的"带控制普攻"；带控制的重击
            // 顿帧未必突出、规则B不一定中）。前3下保持原动作不动。
            ci = 3;
            while (ci < arr.length)
            {
                _heavyIds[int(arr[ci])] = true;
                ci++;
            }
            for each (id in arr)
            {
                n = int(id);
                s = _origStop[n] == undefined ? 0 : Number(_origStop[n]);
                if (s > max1) { max2 = max1; max1 = s; maxId = n; }
                else if (s > max2) { max2 = s; }
            }
            if (max1 >= 250 && max1 >= max2 + 50) _heavyIds[maxId] = true;
            // 轻击动作参照：取盒里第一个非重击段的 attackActions[0]（只取一次）；
            // 盒里全是重击段时用观察到的第1刀兜底。
            if (_lightAct <= 0)
            {
                for each (id in arr)
                {
                    if (_heavyIds[int(id)]) continue;
                    lightId = int(id);
                    break;
                }
                if (lightId <= 0 && _pressFirst > 0) lightId = _pressFirst;
                if (lightId > 0)
                {
                    try
                    {
                        var lsk:* = gd["g_skillList"]["getSkill"](lightId);
                        if (lsk != null) _lightAct = int(lsk["attackActions"][0]);
                    }
                    catch (eLight:Error) { _lightAct = 0; }
                }
            }
            if (_lightAct <= 0) return;
            // 换装目标 = 盒内id ∪ 观察规则判出的重击id（观察到的可能不在盒里
            // ——act驱动段），盒外段靠 curSkillID 每拍都在 ids 首位拿到 scrub。
            targets = [];
            for each (id in arr) targets.push(int(id));
            for (hk in _heavyIds)
            {
                hkn = int(hk);
                if (targets.indexOf(hkn) < 0) targets.push(hkn);
            }
            for each (id in targets)
            {
                n = int(id);
                if (!_heavyIds[n]) continue;
                try
                {
                    var hsk:* = gd["g_skillList"]["getSkill"](n);
                    if (hsk == null) continue;
                    var acts:* = hsk["attackActions"];
                    if (acts == null || !(acts is Array) || (acts as Array).length < 1) continue;
                    // 2026-10-24 修复：原来只检查第一个元素是否已换装，但游戏可能在
                    // 两个 tick 之间重建技能数据，导致第一个元素是轻击但后续元素仍是
                    // 原重击动作。改为始终换装，确保所有元素都是轻击动作。
                    var newArr:Array = [];
                    var k:int = 0;
                    while (k < (acts as Array).length)
                    {
                        newArr.push(_lightAct);
                        k++;
                    }
                    // 2026-10-24 诊断：检查换装前后的 attackActions
                    if (_log != null && n == 130701054)
                    {
                        _log("[J连段诊断] 重击段换装 skill=" + n + " 原=" + acts[0] + " 新=" + _lightAct);
                    }
                    // 【还原记忆·动作】换装前存原数组拷贝，关闭开关时写回
                    if (_origActs[n] == undefined) _origActs[n] = (acts as Array).slice();
                    hsk["attackActions"] = newArr;
                    if (_dressedLogged[n] == undefined)
                    {
                        _dressedLogged[n] = true;
                        if (_log != null) _log("[J连段] 重击段已换轻击动作技能=" + n);
                    }
                }
                catch (eHeavy:Error) {}
            }
        }

        private function kcResolve():*
        {
            var kc:* = null;
            try { kc = _resolve("control.KeyControl"); } catch (e:Error) { kc = null; }
            return kc;
        }

        // 当前配置的攻击键（可被 GameSetMemoryData 重绑定），读不到退回 J=74。
        // 变量声明一律放在 try 之外（ASC 对 try 内声明+返回的组合有编译怪癖）。
        private function attackKey():int
        {
            var kc:* = null;
            var k:int = 0;
            try { kc = kcResolve(); k = kc != null ? int(kc["gAttack_Code"]) : 0; }
            catch (e:Error) {}
            return k > 0 ? k : 74;
        }

        // 当前 stiff（吞键检测用）。读不到（未进入游戏等）按 true 处理。
        private function meStiff():Boolean
        {
            var gd:* = null;
            var me:* = null;
            try { gd = _resolve("data.GameData"); me = gd != null ? gd["me"] : null; }
            catch (e:Error) { me = null; }
            if (me == null) return true;
            var ok:Boolean = true;
            try { ok = Boolean(me["stiff"]); }
            catch (e2:Error) { ok = true; }
            return ok;
        }

        // 与游戏物理按键相同的前置条件：非大厅 / 聊天未输入；"窗口激活"仅对物理按住生效。
        //
        // 2026-10-24 用户实测：窗口挂后台（未选中）时 J 不再连击。根因是这里读的
        // staticCFG.isStageActivate——它只由窗口焦点驱动（StateGamePlay.onStageFoucsInActive
        // 置 false / onStageFocusActive 置 true），并非游戏按键闸门：KeyControl.doKeyDown 与
        // SkillMeActControl.keyDownToCastSkill 都不查它（只查 isHideScene/新手引导/hasMiss 等）。
        // 挂机脚本经 JChainBridge 明确要求连击，窗口焦点不该改变它的行为 → 虚拟按住放宽。
        // 物理按住保留该门：窗口失焦后玩家其实早已松手，而 Flash 不会为失焦期间松开的键
        // 派发 KEY_UP，_phys 可能残留，这扇门兜住"无限连发"。
        private function contextAllows(allowInBg:Boolean):Boolean
        {
            var cfg:* = null;
            var chat:* = null;
            var ok:Boolean = true;
            try { cfg = _resolve("cfg.staticCFG"); } catch (eCfg:Error) { cfg = null; }
            try { chat = _resolve("control.ui.ChatControl"); } catch (eChat:Error) { chat = null; }
            if (cfg != null)
            {
                var active:Boolean = true;
                try { active = Boolean(cfg["isStageActivate"]); } catch (eA:Error) {}
                if (!active && !allowInBg) ok = false;
                else if (Boolean(cfg["isCommonArea"]())) ok = false;
            }
            if (ok && chat != null)
            {
                try
                {
                    if (Boolean(chat["getInstance"]()["isInputFocus"]())) ok = false;
                }
                catch (eInput:Error) {}
            }
            return ok;
        }
    }
}
