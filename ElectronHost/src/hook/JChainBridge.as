package
{
    // F3战斗策略 ↔ J连段(JChainFilter) 的静态桥。
    // Hook 启动时注入 filter 实例；战斗策略在"Boss在场且技能全部不可用(CD)"时
    // hold(true)，让J连段以虚拟按住进入高速连击（不产生物理按键、玩家手感不变）；
    // 任何甩技能/走门/停止/复位路径都必须 hold(false)/clear() 释放——
    // 连发的J按键会 killSkillAct 顶掉技能动作，也会清掉刚放技能的CD/读条。
    public final class JChainBridge
    {
        public static var filter:JChainFilter = null;   // Hook 启动时注入
        private static var _held:Boolean = false;

        // 当前虚拟按住状态（战斗策略/HUD/测试用）。
        public static function get holding():Boolean
        {
            return _held;
        }

        // 虚拟按住开关：状态变化才写 filter，重复调用零成本。
        public static function hold(on:Boolean):void
        {
            if (_held == on) return;
            _held = on;
            if (filter != null) filter.setVirtualHold(on);
        }

        // 兜底释放（脚本停止/复位/异常路径）。
        public static function clear():void
        {
            hold(false);
        }
    }
}
