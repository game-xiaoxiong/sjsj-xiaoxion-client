package
{
    import flash.utils.getDefinitionByName;
    // 创建队伍（SelectPassPanel）的副本筛选逻辑：
    //   活动(4)  = 列表全部副本
    //   其他(6)  = 灵武/武魂秘境
    //   试炼塔(3) = 第 1、2、3、5 项（界面按每行 3 个、1 起始编号）
    // 列表顺序与 AdventureModel.getTeamListByType 一致，即创建队伍弹窗的显示顺序。
    public class DungeonScan
    {
        public static const CHANNELS:Array = [4, 6, 3];
        public static const TOWER_ROWS:Array = [1, 2, 3, 5];
        private static const CHANNEL_NAME:Object = { 4: "活动", 6: "其他", 3: "试炼塔" };

        public static function isTowerRow(pos:int):Boolean
        {
            return TOWER_ROWS.indexOf(pos) >= 0;
        }

        public static function selectKind(group:int, pos:int, title:String, passName:String):String
        {
            var name:String = title + " " + passName;
            if (group == 4) return "activity";
            if (group == 6) return /灵武秘境|武魂秘境/.test(name) ? "lingwu" : "";
            if (group != 3 || !isTowerRow(pos)) return "";
            if (/兵贵神速|秣马厉兵|剑冢/.test(name)) return "tower-basic";
            if (/堕落树妖/.test(name)) return "treeman";
            return "tower-row";
        }

        // 只扫描创建队伍的“活动”(4)，每次调用均读取当前模型，无固定名称/副本ID缓存。
        public static function activityJobs(model:*, dateControl:*, hiddenMap:*, log:Function = null):Array
        {
            if (!model || !dateControl) throw new Error("活动列表或开放日期模块未就绪");
            var result:Array = [], seen:Object = {};
            var list:* = model["getTeamListByType"](4);
            var rows:int = 0, openRows:int = 0, dateClosed:int = 0, hiddenRows:int = 0;
            for (var i:int = 0; list && i < int(list.length); i++)
            {
                var ad:* = list[i];
                if (!ad || int(ad["id"]) <= 0) continue;
                var id:int = int(ad["id"]);
                var passId:int = int(ad["passId"]) > 0 ? int(ad["passId"]) : id;
                var open:Boolean = visibleActivity(ad, dateControl, hiddenMap);
                rows++;
                // 诊断（2026-10-24）：区分"今日未开放"与"原生列表隐藏"，否则 99 行全是
                // 可见=false 时看不出到底哪一类占多数。只对不可见的行再查一次日期。
                if (open) openRows++;
                else if (dateOpen(ad, dateControl)) hiddenRows++;
                else dateClosed++;
                if (log != null) log("[F3活动扫描] 行=" + (i + 1) + " entry=" + id + " pass=" + passId
                    + " 可见=" + open + " 名称=" + ad["title"] + " " + ad["passName"]);
                if (!open || seen["id" + id] || seen["pass" + passId]) continue;
                seen["id" + id] = true; seen["pass" + passId] = true;
                result.push({id:id, passId:passId, name:String(ad["title"]) + " " + String(ad["passName"]),
                    source:"activity", group:4, row:i + 1});
            }
            if (log != null) log("[F3活动扫描汇总] 活动渠道共 " + rows + " 行；今日可见 " + openRows
                + "（去重后入计划 " + result.length + "）；日期未开放 " + dateClosed
                + "；原生列表隐藏 " + hiddenRows);
            return result;
        }

        // 只看开放日期，不看隐藏标记（供 activityJobs 统计"日期未开放 vs 原生列表隐藏"）。
        private static function dateOpen(ad:*, dateControl:*):Boolean
        {
            if (!ad || !dateControl) return false;
            var open:Boolean = true;
            try { open = Boolean(dateControl["checkActivityDateOpen"](int(ad["passId"]), ad["dateList"])); }
            catch (e:Error) { open = true; }
            return open;
        }

        public static function visibleActivity(ad:*, dateControl:*, hiddenMap:*):Boolean
        {
            if (!ad || !dateControl) return false;
            var passId:int = int(ad["passId"]);
            return Boolean(dateControl["checkActivityDateOpen"](passId, ad["dateList"]))
                && (!hiddenMap || int(hiddenMap["getValue"](passId)) != 1);
        }

        public static function jobs(model:*, log:Function = null):Array
        {
            var out:Array = [];
            if (!model) return out;
            // 与创建队伍 SelectPassPanel.initPassList 相同的两条过滤：当天开放 + 非隐藏副本。
            var hidden:* = null;
            var mapCtl:* = null;
            try { hidden = defStatic("func.sportGameThird.data.SportGameActivityConfigData")["getInstance"]()["m_notAdventureIdMap"]; }
            catch (e0:Error) { hidden = null; }
            try { mapCtl = defStatic("ui.adventure.AdventureMapContorl")["getInstance"](); }
            catch (e1:Error) { mapCtl = null; }
            for each (var group:int in CHANNELS)
            {
                var list:* = null;
                try { list = model["getTeamListByType"](group); }
                catch (e:Error) { list = null; }
                if (!list) continue;
                var length:int = int(list["length"]);
                var seen:Object = {};
                for (var i:int = 0; i < length; i++)
                {
                    var ad:* = list[i];
                    if (!ad) continue;
                    var id:int = int(ad["id"]);
                    if (id <= 0) continue;
                    var passId:int = int(ad["passId"]);
                    // UI 按 passId 过滤（dateList/隐藏标记），id 与 passId 不一定相同，用各自字段比对。
                    if (seen[id] || seen[passId]) continue;
                    seen[id] = true;
                    seen[passId] = true;
                    var pos:int = i + 1;
                    var title:String = String(ad["title"]);
                    var passName:String = String(ad["passName"]);
                    var open:Boolean = true;
                    if (mapCtl) { try { open = Boolean(mapCtl["checkActivityDateOpen"](passId, ad["dateList"])); } catch (e2:Error) { open = true; } }
                    var hideFlag:int = 0;
                    if (hidden) { try { hideFlag = int(hidden["getValue"](passId)); } catch (e3:Error) { hideFlag = 0; } }
                    var kind:String = selectKind(group, pos, title, passName);
                    if (log != null)
                        log("[日常扫描] " + CHANNEL_NAME[group] + " 第" + pos + "项 id=" + id
                            + " 开放=" + open + " 隐藏=" + hideFlag + " 类型=" + (kind || "-")
                            + " " + title + " " + passName);
                    if (!open || hideFlag == 1 || !kind) continue;
                    out.push({ id:id, name:title + " " + passName, tower:group == 3, kind:kind,
                               nonGP:kind == "tower-basic", group:group, row:pos });
                }
            }
            if (log != null)
            {
                var names:Array = [];
                for (var n:int = 0; n < out.length; n++) names.push(int(out[n].id) + ":" + String(out[n].name));
                log("[日常发现] 实际要打共=" + out.length + " → " + names.join(" | "));
            }
            return out;
        }

        private static function defStatic(name:String):*
        {
            try { return getDefinitionByName(name); }
            catch (e:Error) { return null; }
        }
    }
}
