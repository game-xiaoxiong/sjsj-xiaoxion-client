package
{
    // 魂力解放流程（SoulForceUnleashedControl.showMovie）会把 SoulModel.curShowSoul
    // 指向刚解放的备选武魂（槽2-4），而 RoomControl.checkCanEnter 用 getCurSoulId()
    // 判断天命兽：备选武魂没带天命兽时 requestAccessToOnePass 直接被
    // "您的出战武魂未携带天命兽"拦截、不建房——F2/F3 会在所有副本间空转并反复弹提示。
    // 这里把面板选中槽强制还原为出战槽（null → getCurSoulId 回退 me.slotID）。
    public final class SoulSelectionFix
    {
        public static function restore(defFunc:Function, log:Function):Boolean
        {
            try
            {
                var sm:* = defFunc("data.soul.SoulModel");
                var gd:* = defFunc("data.GameData");
                var me:* = gd ? gd["me"] : null;
                if (!sm || !me)
                {
                    return false;
                }
                var inst:* = sm["getInstance"]();
                if (!inst)
                {
                    return false;
                }
                var deployed:int = int(me["slotID"]);
                var polluted:int = int(inst["getCurSoulId"]());
                if (deployed > 0 && polluted != deployed)
                {
                    inst["curShowSoul"] = null;
                    if (log != null)
                    {
                        log("[武魂选择还原] 面板选中槽" + polluted
                            + "≠出战槽" + deployed + "（魂力解放切换）→ 已还原为出战槽，"
                            + "避免进本被\"未携带天命兽\"拦截");
                    }
                    return true;
                }
            }
            catch (err:Error)
            {
            }
            return false;
        }
    }
}
