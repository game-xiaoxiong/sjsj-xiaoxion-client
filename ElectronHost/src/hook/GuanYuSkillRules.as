package
{
    // 10501控制器使用的只读决策；不改技能冷却、连段窗口、怪物血量或伤害。
    public final class GuanYuSkillRules
    {
        public static function executeTarget(target:Object):Boolean
        {
            if (!target || target.neutral || !target.monsterInfo
                || int(target.monsterInfo["bossType"]) != 1 || !target.role) return false;
            var role:* = target.role;
            if (!("maxHP" in role) || !("HP" in role)) return false;
            var hp:Number = Number(role["HP"]), max:Number = Number(role["maxHP"]);
            return isFinite(hp) && isFinite(max) && max > 0 && hp > 0 && hp * 4 < max;
        }

        public static function uPhase(game:*, keySkills:Array, now:Number):Object
        {
            var ids:Array = keySkills || [];
            var list:* = game ? game["g_skillList"] : null;
            if (!list) return {ids:[], followUp:false};
            // 与SkillMeActControl.castKeyDownSkill相同：未开二段时先从技能组移除后继技能。
            var children:Object = {};
            for each (var id:int in ids)
            {
                var skill:* = list["getSkill"](id);
                var next:Array = skill && "nextSkillCtrl" in skill ? skill["nextSkillCtrl"] as Array : null;
                for each (var branch:* in next)
                {
                    if (branch is Array)
                        for each (var child:int in branch) children[child] = true;
                    else if (int(branch) > 0) children[int(branch)] = true;
                }
            }
            var roots:Array = [];
            for each (id in ids) if (!children[id]) roots.push(id);

            // 原生U槽为g_KeyNextSkill[0]；只读取状态，不调用会清理按键约束的查询函数。
            var windows:* = "g_KeyNextSkill" in game ? game["g_KeyNextSkill"] : null;
            var window:* = windows ? windows[0] : null;
            if (window && int(window.length) >= 2 && roots.indexOf(int(window[0])) >= 0)
            {
                var first:* = list["getSkill"](int(window[0]));
                var duration:Number = first && "nextSkillCtrlTime" in first ? Number(first["nextSkillCtrlTime"]) : 0;
                var age:Number = now - Number(window[1]);
                var chain:Array = first && "nextSkillCtrl" in first ? first["nextSkillCtrl"] as Array : null;
                var follow:Array = chain && chain.length ? chain[0] as Array : null;
                if (duration > 0 && isFinite(age) && age >= 0 && age < duration && follow && follow.length)
                    return {ids:follow, followUp:true};
            }
            return {ids:roots, followUp:false};
        }
    }
}
