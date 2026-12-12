package
{
    // F1/F2/F3/F4 共用策略表。2026-10-23 放开所有武魂限制：任意出战武魂都执行
    // 统一攻击逻辑（I就绪即按I，I空档期追着锁定目标高频J）；神孙策在此基础上
    // 仅保留 I 蓄力特性（传送门也不再等 I CD）。
    // 策略接口：status、holding、reset()、suspend()、attackAndAdvance(now, passId, portal)。
    public final class SoulCombatRegistry
    {
        public static function supports(soulID:int):Boolean
        {
            return true;   // 放开所有武魂限制：未注册武魂也走统一战斗策略
        }

        public static function create(soulID:int, resolve:Function, log:Function):Object
        {
            return soulID == DailyDungeonPlan.SOUL_SUNCE
                ? new SunCeCombat(resolve, log)
                : new GuanYuCombat(resolve, log);
        }
    }
}
