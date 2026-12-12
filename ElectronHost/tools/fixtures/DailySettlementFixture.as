package
{
    import flash.display.DisplayObject;
    import flash.display.DisplayObjectContainer;
    import flash.display.Sprite;
    import flash.events.Event;
    import flash.events.MouseEvent;

    public class DailySettlementFixture extends Sprite
    {
        include "../../src/hook/farm/DailySettlement.as";

        private var _dailyCombat:*;
        private var rewardPanel:Sprite;
        private var evaluatePanel:Sprite;
        private var controller:RewardFixtureControl = new RewardFixtureControl();
        private var checks:Array = [];
        private var flips:int = 0;
        private var confirms:int = 0;
        private var quickClicks:int = 0;

        public function DailySettlementFixture() { super(); }

        public function run():Array
        {
            _dailyCombat = {reset:function():void {}};
            createReward(false);
            check(dailyHandleSettlement(1000) && flips == 1 && _dailySawReward,
                "settlement flips the first free card and waits on the reward page");
            dailyHandleSettlement(5000);
            check(confirms == 0 && flips == 1, "settlement does not confirm before card animation ends");
            dailyHandleSettlement(6500);
            check(confirms == 1 && flips == 1, "settlement confirms after the animation without reflipping");
            removeChild(rewardPanel); rewardPanel = null;
            check(!dailyHandleSettlement(6600), "settlement completes only after the reward page disappears");

            _dailyCardAt = 0; flips = 0; confirms = 0;
            createReward(true);
            dailyHandleSettlement(10000);
            check(confirms == 0 && flips == 0, "already-flipped cards still wait for their animation");
            dailyHandleSettlement(15500);
            check(confirms == 1 && flips == 0, "already-flipped cards are confirmed without another purchase or flip");
            removeChild(rewardPanel); rewardPanel = null;

            evaluatePanel = new Sprite();
            var content:Sprite = new Sprite();
            content.addEventListener(MouseEvent.CLICK, function(event:MouseEvent):void { quickClicks++; });
            evaluatePanel.addChild(content); addChild(evaluatePanel);
            check(dailyHandleSettlement(16000) && quickClicks == 5,
                "historical team evaluation content receives five quick-end clicks");
            dailyHandleSettlement(16100);
            check(quickClicks == 5, "evaluation fast-forward is not repeatedly clicked each tick");
            removeChild(evaluatePanel); evaluatePanel = null;
            return checks;
        }

        private function createReward(alreadyFlipped:Boolean):void
        {
            controller.flipped = alreadyFlipped;
            rewardPanel = new Sprite(); addChild(rewardPanel);
            var card:Sprite = new Sprite(); card.name = "fla_item0";
            card.addEventListener(MouseEvent.CLICK, function(event:MouseEvent):void
            { flips++; controller.flipped = true; });
            var confirm:Sprite = new Sprite(); confirm.name = "fla_btnConfirm";
            confirm.addEventListener(MouseEvent.CLICK, function(event:MouseEvent):void { confirms++; });
            rewardPanel.addChild(card); rewardPanel.addChild(confirm);
        }

        private function check(value:Boolean, name:String):void
        {
            if (!value) throw new Error(name);
            checks.push(name);
        }

        private function tmFindRewardPanel():* { return rewardPanel; }
        private function tmFindEvaluatePanel():* { return evaluatePanel; }
        private function tmFindRewardCard(panel:*):* { return zcFindChildByName(panel, "fla_item0"); }
        private function dailyInstance(name:String):* { return controller; }
        private function def(name:String):* { return null; }
        private function logLine(message:String):void {}
        private function zcFindChild(root:DisplayObjectContainer, cls:*):* { return null; }

        private function zcFindChildByName(root:DisplayObjectContainer, name:String):DisplayObject
        {
            if (!root) return null;
            for (var i:int = 0; i < root.numChildren; i++)
            {
                var child:DisplayObject = root.getChildAt(i);
                if (child.name == name) return child;
                var found:DisplayObject = zcFindChildByName(child as DisplayObjectContainer, name);
                if (found) return found;
            }
            return null;
        }
    }
}

import flash.events.EventDispatcher;
class RewardFixtureControl extends EventDispatcher
{
    public function RewardFixtureControl() { super(); }
    public var flipped:Boolean = false;
    public function isItemFlip(index:int):Boolean { return flipped; }
}
