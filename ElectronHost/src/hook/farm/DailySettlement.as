        // 复用历史提交476a08c/58bbb5e的评价快进、第一张免费翻牌与确认退出流程。
        private var _dailySawReward:Boolean = false;
        private var _dailyCardAt:int = 0;
        private var _dailyEvalTried:Boolean = false;
        private var _dailyQuietAt:int = 0;

        private function dailyPanel(name:String):*
        {
            var cls:* = def(name);
            return cls ? zcFindChild(stage, cls) : null;
        }

        private function dailyClick(panel:*, name:String):Boolean
        {
            var button:* = panel ? zcFindChildByName(panel as DisplayObjectContainer, name) : null;
            if (!button || !button.visible || !button.mouseEnabled) return false;
            if ("enabled" in button && !button["enabled"]) return false;
            button.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true));
            logLine("[F3结算点击] " + name);
            return true;
        }

        // 返回true表示仍在评价/奖励页面；调用方必须等这些页面完全消失再退出、刷新次数。
        private function dailyHandleSettlement(now:int):Boolean
        {
            var panel:* = tmFindRewardPanel();
            if (panel)
            {
                _dailySawReward = true;
                if (_dailyCombat) _dailyCombat.reset();
                var reward:* = dailyInstance("ui.newReward.RewardControl");
                var flipped:Boolean = Boolean(reward["isItemFlip"](1));
                // 自动/手动已翻开的牌同样等待动画，不从零时间戳直接确认退出。
                if (flipped && _dailyCardAt == 0) _dailyCardAt = now;
                if (!flipped && (_dailyCardAt == 0 || now - _dailyCardAt >= 2000))
                {
                    var card:* = tmFindRewardCard(panel);
                    if (card && card.visible && card.mouseEnabled)
                    {
                        card.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true));
                        _dailyCardAt = now;
                        logLine("[F3结算] 翻第一张免费奖励牌");
                    }
                }
                else if (flipped && now - _dailyCardAt >= 5500)
                {
                    if (!dailyClick(panel, "fla_btnConfirm"))
                    {
                        // 原生RewardControl转发相同事件，兼容资源按钮名称变化。
                        reward["dispatchEvent"](new Event("CLICK_CONFIRM"));
                        logLine("[F3结算] 已发送原生CLICK_CONFIRM");
                    }
                }
                return true;
            }
            panel = tmFindEvaluatePanel();
            if (panel)
            {
                if (_dailyCombat) _dailyCombat.reset();
                if (!_dailyEvalTried)
                {
                    var container:DisplayObjectContainer = panel as DisplayObjectContainer;
                    if (container && container.numChildren > 0)
                    {
                        var content:DisplayObject = container.getChildAt(0);
                        // clickToQuickEnd是private，按历史实现走其监听的内容显示对象。
                        for (var i:int = 0; i < 5; i++) content.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true));
                        _dailyEvalTried = true;
                        logLine("[F3结算] 已快进队伍评价动画");
                    }
                }
                return true;
            }
            panel = dailyPanel("ui.evaluate.EvaluatePanel");
            if (panel)
            {
                if (_dailyCombat) _dailyCombat.reset();
                panel["toEnd"](); panel["onKeyDown"](74);
                return true;
            }
            panel = dailyPanel("ui.room.prepareFight.PrepareFightEvaluatePanel");
            if (panel)
            {
                _dailySawReward = true;
                if (_dailyCombat) _dailyCombat.reset();
                var success:* = zcFindChildByName(panel as DisplayObjectContainer, "fla_mcSuccess");
                if (success) success.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true));
                return true;
            }
            panel = dailyPanel("ui.reward.NewItemRewardPanel");
            if (panel)
            {
                _dailySawReward = true;
                if (_dailyCombat) _dailyCombat.reset();
                if (_dailyCardAt == 0 && dailyClick(panel, "f_btnCard1")) _dailyCardAt = now;
                else if (_dailyCardAt > 0 && now - _dailyCardAt >= 5500) dailyClick(panel, "f_btnYes");
                return true;
            }
            return false;
        }
