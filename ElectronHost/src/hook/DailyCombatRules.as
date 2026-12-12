package
{
    // Pure decisions shared by the live controller and source-executed regression fixtures.
    // 副本名单由 DungeonScan 按创建队伍列表位置决定，这里只保留战斗相关规则。
    public class DailyCombatRules
    {
        public static function quotaLimit(base:int, gp:int, holiday:int, vip:Boolean, nonGP:Boolean):int
        {
            return Math.max(0, base + holiday + (vip && !nonGP ? gp : 0));
        }

        public static function targetAllowed(role:*, me:*, neutral:Boolean):Boolean
        {
            if (!role || !me || int(role.id) == int(me.id)) return false;
            if (!isFinite(Number(role.x)) || !isFinite(Number(role.y))) return false;
            if (!("HP" in role) || !isFinite(Number(role.HP)) || Number(role.HP) <= 0) return false;
            if (("isDead" in role && role.isDead) || ("isDeath" in role && role.isDeath)) return false;
            if (("xRange" in role && Number(role.xRange) < 0) || ("yRange" in role && Number(role.yRange) < 0)) return false;
            if ("mapID" in role && int(role.mapID) > 0 && int(role.mapID) != int(me.mapID)) return false;
            if (neutral) return int(role.social) == 0;
            return int(role.social) != 0 && int(role.social) != int(me.social);
        }

        // 诊断用（2026-10-24）：targetAllowed 拒绝某条目标的**具体原因**。
        // 返回 "" 表示通过。判定顺序与 targetAllowed 完全一致，不新增筛选条件。
        // 用途："怪在屏幕里但 target==null"时（用户实测站着原地不动），把原因打出来。
        public static function targetRejectReason(role:*, me:*):String
        {
            if (!role || !me) return "缺数据";
            if (int(role.id) == int(me.id)) return "是自己";
            if (!isFinite(Number(role.x)) || !isFinite(Number(role.y))) return "坐标无效";
            if (!("HP" in role) || !isFinite(Number(role.HP)) || Number(role.HP) <= 0) return "无HP或HP<=0";
            if (("isDead" in role && role.isDead) || ("isDeath" in role && role.isDeath)) return "已死亡";
            if (("xRange" in role && Number(role.xRange) < 0) || ("yRange" in role && Number(role.yRange) < 0))
                return "屏外(xRange/yRange<0)";
            if ("mapID" in role && int(role.mapID) > 0 && int(role.mapID) != int(me.mapID)) return "不同地图";
            return "";
        }

        // 诊断用：阵营不匹配的原因。neutral=true 要求 social==0，否则要求 social!=0 且 != 己方。
        public static function campRejectReason(role:*, me:*, neutral:Boolean):String
        {
            var social:int = int(role.social);
            if (neutral) return social == 0 ? "" : "阵营=" + social + "(非中立表)";
            if (social == 0) return "social=0(中立怪)";
            if (social == int(me.social)) return "与己方同阵营";
            return "";
        }

        public static function affordable(skill:*, me:*):Boolean
        {
            if (!skill || !me || Number(me.HP) <= 0) return false;
            var cost:Number = Number(skill.consumeMP);
            if (!isFinite(cost)) return false;
            var kind:int = int(skill.consumeType);
            if (kind == 7) return Number(me.HP) - Math.ceil(cost / 10000 * Number(me.maxHP)) >= Number(me.maxHP) * .35;
            var field:String = kind == 1 ? "iCurAMP" : kind == 3 ? "curCMP" : kind == 5 ? "iCurSPV"
                : kind == 8 ? "curEMP" : kind == 9 ? "curGMP" : "MP";
            var available:Number = Number(me[field]);
            return isFinite(available) && available >= (kind == 3 || kind == 5 ? cost : Math.ceil(cost));
        }

        // 按快捷键查就绪技能：该键绑定的技能里，第一个可按键施放、CD=0、资源够的。
        // I/L 等技能键通用（2026-10-24 Boss 应对：L 与 I 共用同一套就绪口径）。
        public static function readySkillByCode(control:*, gd:*, me:*, key:int):*
        {
            if (!gd || key <= 0) return null;
            var ids:* = control ? control["getSkillArrByKeyCode"](key, false) : null;
            for (var i:int = 0; ids && i < ids.length; i++)
            {
                var skill:* = gd["g_skillList"]["getSkill"](int(ids[i]));
                if (skill && Boolean(skill["castByKey"]) && Number(skill["coolTime"]) <= 0
                    && affordable(skill, me)) return skill;
            }
            return null;
        }

        public static function holdTime(skill:*):int
        {
            // 自动蓄力技能由引擎在hitDelay后自动松开/释放，这里只等状态。
            if (Boolean(skill.accumulateSkillAuto) && Boolean(skill.isKeepDelayBuff)) return -1;
            if (int(skill.type) == 4) return Math.max(150, Number(skill.hitDelay) + 120);
            if (Boolean(skill.isKeepDelayBuff)) return Math.max(350, Number(skill.hitDelay) + 150);
            if (int(skill.type) == 10) return Math.max(200, Number(skill.prepareTime) + Number(skill.hitDelay) + 120);
            return 130;
        }

        public static function bodyOnRoute(me:*, target:*, obstacle:*):Boolean
        {
            var dx:Number = Number(target.x) - Number(me.x), dy:Number = Number(target.y) - Number(me.y);
            var length:Number = dx * dx + dy * dy;
            if (length <= 0) return false;
            var t:Number = ((Number(obstacle.x) - Number(me.x)) * dx + (Number(obstacle.y) - Number(me.y)) * dy) / length;
            if (t <= 0 || t >= 1) return false;
            var ox:Number = Number(obstacle.x) - Number(me.x) - t * dx;
            var oy:Number = Number(obstacle.y) - Number(me.y) - t * dy;
            return ox * ox + oy * oy <= Math.pow(Math.max(35, Number(obstacle.xRange) / 2 || 35), 2);
        }
    }
}
