package
{
    public final class DailyDungeonPlan
    {
        public static const SOUL:int = 10501;                       // 旧常量，向后兼容
        public static const SOUL_GUANYU:int = 10501;                // 无双关羽
        public static const SOUL_SUNCE:int = 10217;                 // 神孙策
        public static const PASSES:Array = [122902, 217942, 217922, 700003, 710003, 730002, 181082, 280032, 280041, 290092];
        // 2026-11-07 用户要求：290042/290094/290142 在副本池最后结尾刷（排在所有固定本和
        // 动态活动之后）。这三个副本中有一个无法通关时，整个 F3 停止，不再继续刷其他副本。
        // 290094 不在旧 PASSES 里（可能是动态活动），此处显式声明保证始终排在最后。
        public static const LAST_PASSES:Array = [290042, 290094, 290142];
        // 280041 持戒修身（2026-12-04 用户要求）：定期开放副本，每天只能打 2 次，未开放时自动跳过
        // （enterDailyDungeon 的 visibleActivity/checkTime 校验），次数上限见 limit()。
        // 122902 定身陷阱副本（2026-10-28 用户要求）：定期开放副本，未开放时自动跳过。
        // 放在最前面优先打。机制：进入后一直对着怪物J攻击；副本有陷阱每隔一段时间
        // 需要停止攻击，继续攻击会被定身。战斗策略（GuanYuCombat/SunCeCombat）对
        // passId==122902 特殊处理：只J连段不甩I/L，并定时释放J避免定身。
        // 217942 神君营副本（2026-10-27 用户要求）：定期开放副本，未开放时自动跳过。
        // 通关第一个房间后第二个房间周边传送门可重复进入，每次进入杀死怪物即可，
        // 怪物掉落buff道具，所有房间刷完后进入最上方boss房间刷boss。
        // 现有战斗控制器的传送门逻辑（28724协议）会自动处理房间推进。
        // 217922 神君营副本（2026-10-29 用户要求）：同为神君营，需检查是否开启（同217942），
        // 但刷图机制与普通副本一致（不走 122902 动动停特殊逻辑，也不加 isCampPass）。
        // 2026-10-24 用户要求"F3 动态副本全打"：清空黑名单。此前唯一的排除项 182522
        // （龙穴安魂）是 2026-10-23 ce742df "优化脚本" 在放开副本限制时留下的，
        // 代码/配置/文档里都没有记载排除原因；它和 182512（引火通脉）一样属于活动渠道
        // channel=4 的普通活动本，走统一武魂战斗策略即可。需要重新排除时在此填回 passId。
        public static const BLOCKED_PASSES:Array = [];

        // 2026-11-29 UI 多选：null=全部；否则只刷选中的副本 ID。
        public static var userPassIds:Array = null;
        // 活动副本开关：日常脚本动态获取的活动渠道（source=="activity"）副本。
        public static var userIncludeActivity:Boolean = false;

        public static function setUserPasses(ids:Array):void
        {
            // null = 未配置（兼容老调用）；空数组 = 一个都不刷。
            if (!ids) { userPassIds = null; return; }
            // JS 传来的是字符串数组（逗号分隔拆分后），必须转成 int 才能
            // 与 jobs() 里的 int(job.id)/int(job.passId) 匹配。
            var out:Array = [];
            for each (var v:* in ids)
            {
                var id:int = int(v);
                if (id > 0 && out.indexOf(id) < 0) out.push(id);
            }
            userPassIds = out;
        }

        public static function setUserIncludeActivity(on:Boolean):void
        {
            userIncludeActivity = on;
        }

        // 每天只允许进一次的副本（2026-10-24 用户口径：700003 兵贵神速 只需打一次）。
        //
        // 为什么必须自己记，不能信 getPassComCount：服务器把共享限制组 31 的次数
        // 全部记在组内**另一个副本**头上。实测日志（2026-10-24 11:42）打完一轮 700003：
        //   [F3共享组诊断] 700003 组上限=4 组已用合计=4 组内副本各已用
        //       {700001=0,700002=4,700003=0,700004=0,700005=0,700006=0,700007=0}
        // getPassComCount(700003) 恒为 0 → 旧判断"used==0 就还能打"跨 F3 重启永远为真，
        // 每次重启都会再进一次、再烧掉一次组内次数（11:14 卡死那一轮就白烧了 1 次，
        // 组 31 从此 4/4 打满）。次数是在**进本时**就扣的、失败不返还，所以必须一次只进。
        //
        // 记录存放在 SWF 静态成员里：整局游戏共用一个 SWF 实例，F3 重启/账号切换都保留；
        // 只有游戏页面重载或程序重启会清空（那时服务器次数也已同步，风险很低）。
        public static const PER_DAY_ONCE:Array = [700003];

        private static var g_dayOnce:Object = {};
        private static var g_dayKey:String = "";

        public static function limit(passId:int):int
        {
            if (passId == 700003 || passId == 710003) return 4;
            if (passId == 280041) return 2;
            return passId == 730002 ? 3 : 0;
        }

        public static function remaining(passId:int, used:int, serverRemaining:int):int
        {
            if (used < 0 || serverRemaining < 0) throw new Error("副本次数数据无效");
            // 700003 的4次只用来判断是否已消耗过；本流程最多需要完成1次。
            // 每天一次：先查本会话的"今天已进过"记录。对这些本下面的 used 是死值
            // （见 PER_DAY_ONCE 注释），必须靠记录拦住，否则跨 F3 重启会重复进本、
            // 重复烧掉共享组次数。
            if (isPerDayOnce(passId))
            {
                if (doneToday(passId)) return 0;
                return used == 0 && serverRemaining > 0 ? 1 : 0;
            }
            // 兜底口径（未收录进 PER_DAY_ONCE 时）：700003 每日只需完成 1 次。
            if (passId == 700003) return used == 0 && serverRemaining > 0 ? 1 : 0;
            var cap:int = limit(passId);
            // 新增固定本和动态活动不猜上限，使用原生剩余次数。
            return cap > 0 ? Math.max(0, Math.min(cap - used, serverRemaining)) : serverRemaining;
        }

        public static function shouldEnter(passId:int, used:int, serverRemaining:int):Boolean
        {
            // 700003 只要求当日有一次消耗，不因重启脚本重复刷。
            return remaining(passId, used, serverRemaining) > 0;
        }

        public static function isSupported(soulID:int):Boolean
        {
            return SoulCombatRegistry.supports(soulID);
        }

        // 是否为神孙策分支
        public static function isSunCe(soulID:int):Boolean
        {
            return soulID == SOUL_SUNCE;
        }

        // 是否为无双关羽分支
        public static function isGuanYu(soulID:int):Boolean
        {
            return soulID == SOUL_GUANYU;
        }

        // Pass blacklist: F3 never enters a blocked pass (2026-10-23).
        public static function isBlocked(passId:int):Boolean
        {
            return BLOCKED_PASSES.indexOf(passId) >= 0;
        }

        // 2026-11-07 用户要求：是否是"最后刷"副本（290042/290094/290142）。
        // 这些副本排在副本池最后；其中一个无法通关时整个 F3 停止。
        public static function isLastPass(passId:int):Boolean
        {
            return LAST_PASSES.indexOf(passId) >= 0;
        }

        // —— 每天一次的副本记录（跨 F3 重启，见 PER_DAY_ONCE 注释）——

        public static function isPerDayOnce(passId:int):Boolean
        {
            return PER_DAY_ONCE.indexOf(passId) >= 0;
        }

        // 本地日期键，跨日后自动失效（游戏日常次数也是按自然日重置）。
        private static function dayKey():String
        {
            var d:Date = new Date();
            function p(n:int):String { return n < 10 ? "0" + n : "" + n; }
            return d.getFullYear() + "-" + p(d.getMonth() + 1) + "-" + p(d.getDate());
        }

        // 今天是否已进过该副本。
        public static function doneToday(passId:int):Boolean
        {
            if (g_dayKey == "") g_dayKey = dayKey();
            return Boolean(g_dayOnce[g_dayKey + "_" + passId]);
        }

        // 进本时立刻记（次数是在进本那一刻扣的，不是通关时）：这样卡死/失败那一轮
        // 也不会让下一轮 F3 再进一次、再烧一次组内次数。
        public static function markDoneToday(passId:int):void
        {
            if (g_dayKey == "") g_dayKey = dayKey();
            g_dayOnce[g_dayKey + "_" + passId] = true;
        }

        // 进本失败且从未进入战斗（服务器还没扣次数）时放行，避免误判当天已用。
        public static function releaseToday(passId:int):void
        {
            delete g_dayOnce[dayKey() + "_" + passId];
        }

        public static function jobs(model:*, activities:Array):Array
        {
            var result:Array = [], seen:Object = {};
            for each (var id:int in PASSES)
            {
                var ad:* = model ? model["getDataById"](id) : null;
                var passId:int = ad && int(ad["passId"]) > 0 ? int(ad["passId"]) : id;
                result.push({id:id, passId:passId, name:ad ? String(ad["title"]) + " " + String(ad["passName"]) : String(id), source:"fixed"});
                seen["id" + id] = true; seen["pass" + passId] = true;
            }
            for each (var job:Object in activities)
            {
                if (!job || int(job.id) <= 0 || seen["id" + job.id] || seen["pass" + job.passId]) continue;
                // 2026-11-07：最后刷的三个副本（LAST_PASSES）若出现在动态活动里，也延后到队尾。
                if (LAST_PASSES.indexOf(int(job.id)) >= 0 || LAST_PASSES.indexOf(int(job.passId)) >= 0) continue;
                seen["id" + job.id] = true; seen["pass" + job.passId] = true;
                result.push(job);
            }
            // 2026-11-07 用户要求：290042/290094/290142 在副本池最后结尾刷。
            for each (var lastId:int in LAST_PASSES)
            {
                if (seen["id" + lastId]) continue;
                var lastAd:* = model ? model["getDataById"](lastId) : null;
                var lastPassId:int = lastAd && int(lastAd["passId"]) > 0 ? int(lastAd["passId"]) : lastId;
                result.push({id:lastId, passId:lastPassId,
                    name:lastAd ? String(lastAd["title"]) + " " + String(lastAd["passName"]) : String(lastId),
                    source:"last"});
                seen["id" + lastId] = true; seen["pass" + lastPassId] = true;
            }
            // 用户在菜单勾选的分组：只保留选中的 job。活动副本单独按开关放行。
            if (userPassIds || userIncludeActivity)
            {
                var picked:Array = [];
                for each (var j:Object in result)
                {
                    var idHit:Boolean = userPassIds && (userPassIds.indexOf(int(j.id)) >= 0 || userPassIds.indexOf(int(j.passId)) >= 0);
                    var actHit:Boolean = userIncludeActivity && j.source == "activity";
                    if (idHit || actHit) picked.push(j);
                }
                return picked;
            }
            return result;
        }

        // 读取刷新5377后的模型；入场id与实际PassID分开使用，兼容活动别名。
        public static function quota(game:*, model:*, room:*, job:Object, completed:int = 0):Object
        {
            var ad:* = model["getDataById"](int(job.id));
            var pass:* = game["g_passKeyBox"]["getValue"](int(job.passId));
            if (!pass) pass = game["g_passKeyBox"]["getValue"](int(job.id));
            if (!ad || !pass) return null;
            var passId:int = int(pass["id"]) > 0 ? int(pass["id"]) : int(job.passId);
            var group:* = int(pass["limitGroup"]) > 0
                ? game["g_limitGroupBox"]["getValue"](int(pass["limitGroup"])) : null;
            if (int(pass["limitGroup"]) > 0 && !group) throw new Error("缺少副本限制组：" + pass["limitGroup"]);
            var vip:Boolean = int(game["me"]["vipStatus"]) == 1 || int(game["me"]["vipStatus"]) == 3;
            var counts:Array = ad["countList"] as Array;
            var limited:Boolean = group != null || (counts && counts.length > 1) || int(pass["cycleCount"]) > 0;
            var used:int = 0, usedSelf:int = 0, total:int = 0;
            if (group)
            {
                for each (var id:int in group["passIdArr"]) used += int(game["g_comPassList"]["getPassComCount"](id));
                // 本副本自己的当日消耗（与组内合计分开）：上限 cap 必须按它算，见下方 todo。
                usedSelf = int(game["g_comPassList"]["getPassComCount"](passId));
                total = int(group["maxCnt"]) + (vip ? int(group["gpExtra"]) : 0)
                    + (Boolean(game["holiday"]) ? int(group["holidayExtra"]) : 0);
            }
            else
            {
                usedSelf = int(game["g_comPassList"]["getPassComCount"](passId));
                used = usedSelf;
                total = counts && counts.length ? int(counts[0]) : int(pass["cycleCount"]);
                if (vip && counts && counts.length > 1) total += int(counts[1]);
                if (Boolean(game["holiday"]) && counts && counts.length > 2) total += int(counts[2]);
            }
            var serverRemaining:int = limited ? Math.max(0, total - used) : 0;
            if (group) serverRemaining = Math.max(0, int(room["getAdventuneTime"](passId)));
            // cap（limit()）是"本副本自己最多刷几次"，所以用 usedSelf 而不是组内合计：
            // 组内兄弟本先消耗完次数时，用合计会让 cap-used 提前归零，把本副本挤成"剩余0"。
            // 组池本身由 serverRemaining 约束，不会被这里绕过。
            var todo:int = limited ? remaining(int(job.id), usedSelf, serverRemaining) : (completed > 0 ? 0 : 1);
            return {entryId:int(job.id), passId:passId, used:used, usedSelf:usedSelf, total:total, limited:limited,
                serverRemaining:serverRemaining, remaining:todo, group:int(pass["limitGroup"]),
                detail:groupDetail(game, room, pass)};
        }

        // 诊断（2026-10-24）：共享限制组(limitGroup)的构成 + 组内每个副本各消耗多少次。
        // 用于确认"动态活动副本只打一个"是否为**共享配额池**——同一组共用一个剩余次数池，
        // 打空一个之后组内其它副本的 remaining 必然为 0（服务器配给，不是脚本少打）。
        public static function groupDetail(game:*, room:*, pass:*):String
        {
            var gid:int = int(pass["limitGroup"]);
            if (gid <= 0) return "无共享组(limitGroup=0，次数按副本各算各的)";
            var group:* = game["g_limitGroupBox"]["getValue"](gid);
            if (!group) return "共享组=" + gid + " 但组数据缺失";
            var vip:Boolean = int(game["me"]["vipStatus"]) == 1 || int(game["me"]["vipStatus"]) == 3;
            var used:int = 0;
            var parts:Array = [];
            for each (var pid:int in group["passIdArr"])
            {
                var usedHere:int = int(game["g_comPassList"]["getPassComCount"](pid));
                used += usedHere;
                parts.push(pid + "=" + usedHere);
            }
            var total:int = int(group["maxCnt"]) + (vip ? int(group["gpExtra"]) : 0)
                + (Boolean(game["holiday"]) ? int(group["holidayExtra"]) : 0);
            var shared:String = "";
            if (room)
            {
                try { shared = " getAdventuneTime(组级剩余)=" + int(room["getAdventuneTime"](pass["id"])); }
                catch (ignored:Error) {}
            }
            return "共享组=" + gid + " 组上限=" + total + " 组已用合计=" + used
                + " 组剩余=" + Math.max(0, total - used) + shared
                + " vip=" + vip + " 组内副本各已用{" + parts.join(",") + "}";
        }
    }
}

