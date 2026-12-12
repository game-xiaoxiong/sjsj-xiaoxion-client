package
{
    // 弹道/落点陷阱"值不值得躲"过滤器（2026-10-20 需求：只躲带击倒性质的）。
    //
    // 依据 sj-source 反编译源码：
    //  - ShootData.hurtAction 读自弹道配置 propShootSkill 的 hurtAction 字段
    //    （DataSkillControl.getShootSkillDataFromListOrXML:845），克隆时保留
    //    （ShootData.clone:654），所以 g_shootList 里的每条弹道客户端都能读到。
    //  - 命中时 HurtData.m_hurterAction 取该值（AttackControl:174），受击分派
    //    （HurtActControl.addBulletHurtData:186-198）：
    //      -2 = NoHurtAct（只掉血、无受击动作）
    //      -1 = HurtActBulletSuper（霸体受击，不产生位移/倒地）
    //      >=0 = 强制受害者播放的动作 id
    //  - 动作 id 语义（SkillBehaviac:121/475/568、MoveAllPlayerControl:826、
    //    HurtActBullet:233 特判、BuffDamageFloor 强制 actID 12=倒地）：
    //      8/9 = 击飞起/落、12 = 倒地、10 = 死亡、11 = 空中。
    //    只有 8/9/12 会把角色钉在不可行动状态，即"击倒性质"。
    //    普通受击硬直（其余动作 id 或 0）只掉血不影响走位 → 不躲。
    public final class DodgeFilter
    {
        // 是否为带击倒性质的弹道/落点陷阱。
        // 动态对象缺字段时读出 undefined → 0 → 不躲；
        // 封闭类属性不存在会抛 ReferenceError，此时退回旧行为（照躲），安全优先。
        public static function isKnockdownShoot(sd:Object):Boolean
        {
            if (!sd) return false;
            var ha:int = 0;
            try
            {
                ha = int(sd["hurtAction"]);
            }
            catch (e:Error)
            {
                return true;
            }
            return ha == 8 || ha == 9 || ha == 12;
        }
    }
}
