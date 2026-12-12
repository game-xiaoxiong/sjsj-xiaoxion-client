package
{
    public class BattleTargets
    {
        public static function collect(resolve:Function, me:*, includeNeutral:Boolean = true,
            onExcluded:Function = null):Array
        {
            var result:Array = [], seen:Object = {};
            var camp:* = resolve("control.skill.HitTestCampManage");
            if (camp)
            {
                var maps:Array = camp["getEnemyMap"](int(me.social));
                // getEnemyMap returns a reused scratch array: consume before any other camp lookup.
                for (var i:int = 0; i < maps.length; i++) append(result, seen, maps[i], me, false, resolve, onExcluded);
                if (includeNeutral) append(result, seen, camp["getNeutralMap"](), me, true, resolve, onExcluded);
            }
            else
            {
                var gd:* = resolve("data.GameData");
                if (gd && gd["g_monsterList"]) append(result, seen, gd["g_monsterList"]["map"], me, false, resolve, onExcluded);
                var model:* = resolve("data.player.PlayerModel");
                if (model && model["m_playerList"]) append(result, seen, model["m_playerList"]["map"], me, false, resolve, onExcluded);
            }
            return result;
        }

        // 诊断（2026-10-24）：collect 返回空但屏幕里明明有怪时，dump 阵营表原始内容 +
        // 每条 targetAllowed 的拒绝原因 + 全局怪物表快照。只读、不改筛选结果。
        // 由战斗策略在"无目标"分支限频调用，让状态串从"等待怪物"变成可定位的因。
        public static function noTargetReason(resolve:Function, me:*):String
        {
            var camp:* = resolve("control.skill.HitTestCampManage");
            if (!camp) return "阵营表不可用(HitTestCampManage缺失，退回全局怪物表)";
            var own:int = int(me["social"]);
            var state:Object = {counts:{}, first:"", total:0, neutral:0};
            var enemyMaps:Array = camp["getEnemyMap"](own);
            if (enemyMaps)
            {
                for (var i:int = 0; i < enemyMaps.length; i++)
                {
                    var list:Array = contentOf(enemyMaps[i]);
                    for (var j:int = 0; j < list.length; j++) inspect(state, list[j], me, false);
                }
            }
            var neutralList:Array = contentOf(camp["getNeutralMap"]());
            for (var k:int = 0; k < neutralList.length; k++) inspect(state, neutralList[k], me, true);
            var text:String = "阵营表 me.social=" + own
                + " 敌方=" + (state.total - state.neutral) + " 中立=" + state.neutral;
            if (state.total == 0)
            {
                text += " → 阵营表为空(怪物未addRole进阵营表)";
            }
            else
            {
                var parts:Array = [];
                for (var key:String in state.counts) parts.push(key + "=" + state.counts[key]);
                text += " → 全部被排除{" + parts.join(",") + "}";
                if (state.first != "") text += " 首个=" + state.first;
            }
            var raw:String = rawMonsterSnapshot(resolve, me);
            if (raw != "") text += "；" + raw;
            return text;
        }

        // 阵营表 Map / Dictionary / Array 三种容器统一取出条目列表。
        private static function contentOf(map:*):Array
        {
            if (!map) return [];
            var content:* = "content" in map ? map["content"] : map;
            if (!content) return [];
            if (content is Array) return content;
            var out:Array = [];
            for each (var role:* in content) out.push(role);
            return out;
        }

        private static function inspect(state:Object, role:*, me:*, neutral:Boolean):void
        {
            state.total++;
            if (neutral) state.neutral++;
            var why:String = DailyCombatRules.targetRejectReason(role, me);
            if (why == "") why = DailyCombatRules.campRejectReason(role, me, neutral);
            if (why == "") why = "通过";
            state.counts[why] = int(state.counts[why]) + 1;
            if (state.first == "") state.first = roleBrief(role) + " [" + why + "]";
        }

        private static function roleBrief(role:*):String
        {
            if (!role) return "null";
            return "id=" + briefNum(role, "id")
                + ("classID" in role ? " classID=" + int(role["classID"]) : "")
                + " social=" + briefNum(role, "social")
                + ("HP" in role ? " HP=" + Number(role["HP"]) : "")
                + " x=" + briefNum(role, "x") + " y=" + briefNum(role, "y")
                + ("xRange" in role ? " xRange=" + Number(role["xRange"]) : "")
                + ("yRange" in role ? " yRange=" + Number(role["yRange"]) : "")
                + ("mapID" in role ? " mapID=" + int(role["mapID"]) : "")
                + ("isDead" in role ? " isDead=" + role["isDead"] : "");
        }

        // 封闭类上取不存在的字段会抛 #1010，一律先 in 再取。
        private static function briefNum(role:*, field:String):String
        {
            return field in role ? String(Number(role[field])) : "?";
        }

        // 全局怪物表快照：怪物存在但没进阵营表时，这里能看到它（含屏内/存活过滤）。
        private static function rawMonsterSnapshot(resolve:Function, me:*):String
        {
            var gd:* = resolve("data.GameData");
            var list:* = gd ? gd["g_monsterList"] : null;
            if (!list || !("map" in list)) return "";
            var roles:Array = contentOf(list["map"]);
            var sameMap:int = 0, untagged:int = 0, alive:int = 0;
            var sample:String = "";
            for (var i:int = 0; i < roles.length; i++)
            {
                var r:* = roles[i];
                if (!r) continue;
                if ("mapID" in r && int(r["mapID"]) > 0 && int(r["mapID"]) != int(me["mapID"])) continue;
                sameMap++;
                // mapID=0 是"没标地图"的残留条目（死亡尸体/场景物件），不一定是本图怪物——
                // 单独计数，否则"同图有怪"会误导成阵营表漏注册。
                if ("mapID" in r && int(r["mapID"]) == 0) untagged++;
                if ("xRange" in r && Number(r["xRange"]) < 0) continue;
                if ("yRange" in r && Number(r["yRange"]) < 0) continue;
                if (("isDead" in r && r["isDead"]) || ("isDeath" in r && r["isDeath"])) continue;
                if (!("HP" in r) || Number(r["HP"]) <= 0) continue;
                alive++;
                if (sample == "") sample = roleBrief(r);
            }
            return "全局怪物表 同图=" + sameMap + "（其中未标地图=" + untagged + "）"
                + " 屏内且存活=" + alive
                + (sample != "" ? " 样本=" + sample : "");
        }

        private static function append(result:Array, seen:Object, map:*, me:*, neutral:Boolean,
            resolve:Function, onExcluded:Function):void
        {
            if (!map) return;
            var content:* = "content" in map ? map["content"] : map;
            for each (var role:* in content)
            {
                if (!DailyCombatRules.targetAllowed(role, me, neutral) || seen[int(role.id)]) continue;
                seen[int(role.id)] = true;
                var info:* = monsterInfo(resolve, role);
                // 同原生isShowTransport/allBossBeKilled使用的怪物分类。
                // 类型3不计入清场；所有共用刷图调用方都应在选目标之前忽略它。
                if (info && int(info["bossType"]) == 3)
                {
                    if (onExcluded != null)
                    {
                        try { onExcluded({id:int(role.id), role:role, neutral:neutral, monsterInfo:info}); }
                        catch (ignored:Error) { } // 诊断不能改变目标筛选结果。
                    }
                    continue;
                }
                var dx:Number = Number(role.x) - Number(me.x), dy:Number = Number(role.y) - Number(me.y);
                result.push({id:int(role.id), x:Number(role.x), y:Number(role.y), dist:Math.sqrt(dx * dx + dy * dy),
                             role:role, neutral:neutral, monsterInfo:info});
            }
        }

        private static function monsterInfo(resolve:Function, role:*):*
        {
            if (!role || !("classID" in role)) return null;
            var monsterClass:* = resolve("data.MonsterData");
            if (monsterClass && !(role is monsterClass)) return null;
            var control:* = resolve("control.data.DataMonsterControl");
            return control ? control["getInstance"]()["getMonInfo"](int(role["classID"])) : null;
        }

        public static function nearest(targets:Array, me:*, blockedAhead:Boolean = false):Object
        {
            var enemy:Object = null, obstacle:Object = null;
            for (var i:int = 0; i < targets.length; i++)
            {
                var item:Object = targets[i];
                if (!item.neutral && (!enemy || item.dist < enemy.dist)) enemy = item;
                if (item.neutral && (!obstacle || item.dist < obstacle.dist)) obstacle = item;
            }
            if (!enemy) return obstacle;
            if (obstacle && obstacle.dist < 340 && (blockedAhead || DailyCombatRules.bodyOnRoute(me, enemy.role, obstacle.role))) return obstacle;
            return enemy;
        }

        // 最近的MonBossType=1 Boss（F3 Boss优先：L技能与CD期J补刀都围着它打）。
        // 场景物件(bossType=3)已在 collect 阶段排除；中立阻挡物不算Boss。
        public static function nearestBoss(targets:Array):Object
        {
            var best:Object = null;
            for (var i:int = 0; i < targets.length; i++)
            {
                var item:Object = targets[i];
                if (!item || item.neutral || !item.monsterInfo) continue;
                if (int(item.monsterInfo["bossType"]) != 1) continue;
                if (!best || item.dist < best.dist) best = item;
            }
            return best;
        }

        // True when the map grid stops movement before the target, i.e. a destructible blocker is in the way.
        public static function blockedOnRoute(resolve:Function, me:*, target:Object):Boolean
        {
            if (!target) return false;
            var cls:* = resolve != null ? resolve("control.map.MapGridControl") : null;
            var grid:* = cls ? cls["getInstance"]() : null;
            if (!grid || !grid["m_mapGridBtd"]) return false;
            var dx:Number = Number(target.x) - Number(me.x), dy:Number = Number(target.y) - Number(me.y);
            var len:Number = Math.sqrt(dx * dx + dy * dy);
            if (len < 50) return false;
            var steps:int = Math.max(2, Math.min(12, Math.floor(len / 22)));
            for (var i:int = 1; i <= steps; i++)
            {
                var t:Number = i / (steps + 1);
                if (!grid["checkCanMove"](Number(me.x) + dx * t, Number(me.y) + dy * t)) return true;
            }
            return false;
        }
    }
}
