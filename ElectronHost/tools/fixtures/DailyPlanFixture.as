package
{
    public class DailyPlanFixture
    {
        private var checks:Array = [];
        public function DailyPlanFixture() {}
        private function check(value:Boolean, label:String):void
        {
            if (!value) throw new Error(label);
            checks.push(label);
        }

        public function run():Array
        {
            check(DailyDungeonPlan.PASSES.join(",") == "122902,217942,217922,700003,710003,730002,181082,280032,280041,290092",
                "fixed queue includes all requested dungeons in order (last-pass dungeons moved to LAST_PASSES)");
            check(DailyDungeonPlan.LAST_PASSES.join(",") == "290042,290094,290142",
                "the three last-farmed passes are ordered at the very end");
            check(DailyDungeonPlan.isLastPass(290042) && DailyDungeonPlan.isLastPass(290094)
                && DailyDungeonPlan.isLastPass(290142) && !DailyDungeonPlan.isLastPass(290092),
                "isLastPass identifies exactly the three end-of-pool dungeons");
            var list:Array = [ad(500001,600001),ad(500002,600002),ad(500003,600003),ad(500004,600004),
                ad(500001,600001),ad(500005,600002),ad(181082,181082)];
            list[2].dateList = ["closed"];
            var flags:Object = {600004:1};
            var calls:Array = [];
            var model:Object = {};
            model.getTeamListByType = function(group:int):Array { calls.push(group); return list; };
            model.getDataById = function(id:int):Object { return ad(id,id); };
            var dates:Object = {checkActivityDateOpen:function(id:int, dates:Array):Boolean
                { return !dates.length || dates[0] != "closed"; }};
            var hidden:Object = {getValue:function(id:int):* { return flags[id]; }};
            var activities:Array = DungeonScan.activityJobs(model, dates, hidden);
            check(calls.join(",") == "4", "dynamic discovery reads exactly the native activity channel four");
            check(activities.length == 3 && activities[0].id == 500001 && activities[1].id == 500002,
                "dynamic activities respect open dates, hidden flags and duplicate aliases");
            check(activities[0].passId == 600001, "dynamic discovery preserves entry ID separately from actual PassID");
            var jobs:Array = DailyDungeonPlan.jobs(model, activities);
            var ids:Array = [];
            for each (var job:Object in jobs) ids.push(job.id);
            check(ids.join(",") == "122902,217942,217922,700003,710003,730002,181082,280032,280041,290092,500001,500002,290042,290094,290142",
                "last-farmed passes append after dynamic jobs at the very end of the pool");
            // 2026-11-07：如果 LAST_PASSES 副本出现在动态活动列表里，也要延后到队尾。
            var activitiesWithLast:Array = activities.concat([ad(290042, 290042)]);
            var jobsWithLast:Array = DailyDungeonPlan.jobs(model, activitiesWithLast);
            var idsWithLast:Array = [];
            for each (var jobWL:Object in jobsWithLast) idsWithLast.push(jobWL.id);
            check(idsWithLast[idsWithLast.length - 3] == 290042
                && idsWithLast[idsWithLast.length - 2] == 290094
                && idsWithLast[idsWithLast.length - 1] == 290142
                && idsWithLast.indexOf(290042) == idsWithLast.length - 3,
                "a LAST_PASSES dungeon discovered as dynamic activity is still deferred to the pool tail");
            list.shift(); flags[600002] = 1; list.push(ad(510001,610001));
            activities = DungeonScan.activityJobs(model, dates, hidden);
            ids = [];
            for each (job in activities) ids.push(job.id);
            check(calls.length == 2 && ids.indexOf(510001) >= 0 && ids.indexOf(500002) < 0,
                "new scans observe changed activity IDs and current visibility without caching names");

            var count:Object = {100:1,101:0,181082:1,280032:1,700003:0};
            var passData:Object = {
                600001:{id:600001,limitGroup:77,cycleCount:0},
                181082:{id:181082,limitGroup:0,cycleCount:0},
                280032:{id:280032,limitGroup:0,cycleCount:3},
                700003:{id:700003,limitGroup:0,cycleCount:4},
                610001:{id:610001,limitGroup:0,cycleCount:0}
            };
            var definitions:Object = {
                500001:ad(500001,600001),181082:ad(181082,181082),280032:ad(280032,280032),
                700003:ad(700003,700003),510001:ad(510001,610001)
            };
            definitions[181082].countList = [2,1,1];
            definitions[700003].countList = [4,0];
            var groups:Object = {77:{maxCnt:2,gpExtra:2,holidayExtra:1,passIdArr:[100,101]}};
            var game:Object = {me:{vipStatus:1},holiday:false,
                g_passKeyBox:{getValue:function(id:int):* { return passData[id]; }},
                g_limitGroupBox:{getValue:function(id:int):* { return groups[id]; }},
                g_comPassList:{getPassComCount:function(id:int):int { return int(count[id]); }}};
            var quotaModel:Object = {getDataById:function(id:int):* { return definitions[id]; }};
            var nativeRemaining:int = 3, nativeQuery:int = 0;
            var room:Object = {getAdventuneTime:function(id:int):int { nativeQuery=id;return nativeRemaining; }};
            job = {id:500001,passId:600001};
            var q:Object = DailyDungeonPlan.quota(game,quotaModel,room,job);
            check(q.used == 1 && q.total == 4 && q.remaining == 3 && nativeQuery == 600001,
                "dynamic limited jobs use the shared group and actual native PassID");
            count[101] = 1; nativeRemaining = 2;
            q = DailyDungeonPlan.quota(game,quotaModel,room,job);
            check(q.used == 2 && q.remaining == 2, "shared difficulty consumption reduces the current dynamic job quota");
            game.holiday = true; nativeRemaining = 3;
            q = DailyDungeonPlan.quota(game,quotaModel,room,job);
            check(q.total == 5 && q.remaining == 3, "dynamic group quota respects native holiday and GP extras");
            // 共享限制组诊断（2026-10-24）：动态活动副本"只打一个"时用它区分
            // "共享配额池被组内兄弟本打空" 与 "脚本漏选副本"。
            count[100] = 1; count[101] = 0; nativeRemaining = 3; game.holiday = false;
            var detail:String = DailyDungeonPlan.groupDetail(game, room, passData[600001]);
            check(detail.indexOf("共享组=77") >= 0 && detail.indexOf("组上限=4") >= 0
                && detail.indexOf("组已用合计=1") >= 0 && detail.indexOf("组剩余=3") >= 0
                && detail.indexOf("getAdventuneTime(组级剩余)=3") >= 0
                && detail.indexOf("100=1,101=0") >= 0,
                "shared group diagnostic lists per-pass consumption and the group-wide remaining");
            q = DailyDungeonPlan.quota(game, quotaModel, room, job);
            check(int(q.remaining) == 3 && String(q.detail).indexOf("共享组=77") >= 0,
                "quota carries the shared group detail so the skip reason can be explained");
            count[100] = 4; count[101] = 0; nativeRemaining = 0;
            q = DailyDungeonPlan.quota(game, quotaModel, room, job);
            check(int(q.remaining) == 0 && String(q.detail).indexOf("组剩余=0") >= 0
                && String(q.detail).indexOf("getAdventuneTime(组级剩余)=0") >= 0,
                "an exhausted shared pool reports zero remaining for the sibling dungeon too");
            game.holiday = false;
            q = DailyDungeonPlan.quota(game,quotaModel,room,{id:181082,passId:181082});
            check(q.limited && q.total == 3 && q.remaining == 2,
                "181082 uses configured counts instead of a guessed fixed cap");
            game.holiday = true;
            q = DailyDungeonPlan.quota(game,quotaModel,room,{id:181082,passId:181082});
            check(q.total == 4 && q.remaining == 3, "non-group quota includes configured holiday counts");
            q = DailyDungeonPlan.quota(game,quotaModel,room,{id:280032,passId:280032});
            check(q.limited && q.remaining == 2, "280032 can read its own cycle count limit");
            q = DailyDungeonPlan.quota(game,quotaModel,room,{id:700003,passId:700003});
            check(q.remaining == 1, "legacy 700003 one-run policy remains intact with the expanded queue");
            count[700003] = 1;
            check(DailyDungeonPlan.quota(game,quotaModel,room,{id:700003,passId:700003}).remaining == 0,
                "legacy 700003 remains skipped after a consumed attempt");
            q = DailyDungeonPlan.quota(game,quotaModel,room,{id:510001,passId:610001});
            check(!q.limited && q.remaining == 1, "unlimited activity is scheduled exactly once per F3 run");
            q = DailyDungeonPlan.quota(game,quotaModel,room,{id:510001,passId:610001},1);
            check(q.remaining == 0, "unlimited activity does not loop when its server count stays unchanged");
            check(DailyDungeonPlan.quota(game,quotaModel,room,{id:999999,passId:999999}) == null,
                "missing dungeon configuration can be skipped without blocking the queue");
            // 共享组里"自己带上限的固定本"（2026-10-24）：cap 必须按本副本自己的消耗算，
            // 不能用组内合计——组内兄弟本先消耗会让 cap-used 提前归零，把本副本挤成"剩余0"。
            game.holiday = false;
            count[710003] = 0; count[500001] = 3; nativeRemaining = 2;
            groups[88] = {maxCnt:6,gpExtra:0,holidayExtra:0,passIdArr:[710003,500001]};
            passData[710003] = {id:710003,limitGroup:88,cycleCount:4};
            definitions[710003] = ad(710003,710003);
            q = DailyDungeonPlan.quota(game,quotaModel,room,{id:710003,passId:710003});
            check(int(q.used) == 3 && int(q.usedSelf) == 0 && int(q.remaining) == 2,
                "a capped dungeon in a shared group caps against its own consumption, not the group sum");
            check(DailyDungeonPlan.remaining(710003, 3, 2) == 1
                && DailyDungeonPlan.remaining(710003, 0, 2) == 2,
                "the group sum would have starved the dungeon while its own usage did not");
            // 700003 共享组实测（2026-10-24 hook-log-50469）：700003 与 700001/700002/700004~700007
            // 共用 limitGroup=31（组上限4、组已用1、组剩余3），700003 自己一次没刷过，却被旧的
            // "serverRemaining >= limit(700003)=4" 判成不可刷 → 整轮 F3 一个本都没进。
            game.holiday = false; nativeRemaining = 3;
            groups[31] = {maxCnt:4,gpExtra:2,holidayExtra:1,
                passIdArr:[700001,700002,700003,700004,700005,700006,700007]};
            count[700001] = 0; count[700002] = 1; count[700003] = 0;
            passData[700003] = {id:700003,limitGroup:31,cycleCount:4};
            q = DailyDungeonPlan.quota(game,quotaModel,room,{id:700003,passId:700003});
            check(int(q.used) == 1 && int(q.usedSelf) == 0 && int(q.remaining) == 1,
                "700003 in a shared group still runs once today when its own count is zero");
    // —— 每天一次的跨会话记录（2026-10-24 hook-log-50469 复现）——
    // 服务器把共享组 31 的次数记在 700002 头上，700003 自己的计数恒为 0，所以
    // "used==0 就能再打" 跨 F3 重启永远为真，每次重启再进一次再烧一次组内次数。
    check(DailyDungeonPlan.isPerDayOnce(700003) && !DailyDungeonPlan.isPerDayOnce(710003),
        "700003 is the only per-day-once pass in the plan");
    check(!DailyDungeonPlan.doneToday(700003), "a fresh day has no per-day-once record");

    DailyDungeonPlan.markDoneToday(700003);
    check(DailyDungeonPlan.doneToday(700003), "markDoneToday records the pass for the current day");
    // 回归点：本本计数恒为 0、组内还有余量时也不能再进。
    check(DailyDungeonPlan.remaining(700003, 0, 99) == 0,
        "per-day-once blocks the next F3 run even when the own count is zero and the group pool has room");
    q = DailyDungeonPlan.quota(game, quotaModel, room, {id:700003, passId:700003});
    check(int(q.remaining) == 0, "quota agrees that 700003 is done for today in the shared group");

    // 不影响别的本，也不影响"真的报出过自身计数"的旧口径。
    check(DailyDungeonPlan.remaining(710003, 0, 3) == 3,
        "other passes keep their normal quota after 700003 is marked done");
    check(DailyDungeonPlan.remaining(700003, 1, 3) == 0,
        "a reported own count still keeps 700003 at one run per day");

    // 进本失败且从未进入战斗 → 放行，今天还能打。
    DailyDungeonPlan.releaseToday(700003);
    check(!DailyDungeonPlan.doneToday(700003)
        && DailyDungeonPlan.remaining(700003, 0, 3) == 1,
        "releaseToday lets an unstarted entry take its one run again");

    DailyDungeonPlan.releaseToday(700003);   // 清理静态记录，避免影响其它用例
            check(DailyDungeonPlan.remaining(700003, 0, 3) == 1
                && DailyDungeonPlan.remaining(700003, 1, 3) == 0
                && DailyDungeonPlan.remaining(700003, 0, 0) == 0,
                "700003 needs only one shared-pool slot today, not the whole private cap");
            return checks;
        }

        private function ad(id:int, passId:int):Object
        {
            return {id:id,passId:passId,title:"activity",passName:String(id),dateList:[],countList:[],vit:0};
        }
    }
}
