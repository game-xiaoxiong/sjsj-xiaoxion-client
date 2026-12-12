package
{
    import flash.display.Sprite;
    import flash.external.ExternalInterface;
    import flash.text.TextField;

    // 离线回归：AS3 同步调用 preload 的 mytPKBrainTick，并解析返回的 myt-json-v1 封套。
    [SWF(width="500", height="120", frameRate="30", backgroundColor="#ffffff")]
    public class PKBrainSmoke extends Sprite
    {
        private var _text:TextField = new TextField();

        public function PKBrainSmoke()
        {
            _text.width = 480;
            _text.text = "PK brain tick fixture";
            addChild(_text);
            ExternalInterface.marshallExceptions = true;
            ExternalInterface.addCallback("mytRunBrainTicks", runTicks);
        }

        // 和 mythkF9.brainTick 相同的调用方式；返回每一拍解析出的动作。
        public function runTicks(count:int):String
        {
            var out:Array = [];
            for (var i:int = 0; i < count; i++)
            {
                var obs:Object = {matchKey:"flash", now:1000 + i * 100, jRange:45, kjRange:120, canTrack:true,
                    me:{x:500, y:300, hp:1000, maxHp:1000},
                    enemy:{x:i == 0 ? 800 : 530, y:300, hp:1000, maxHp:1000, skill:0,
                        skillName:"中文技能\"\\", skillRangeX:0, skillRangeY:0},
                    relative:{dx:i == 0 ? 300 : 30, dy:0},
                    readySkills:[], hazards:[], grid:{available:false}};
                var reply:* = ExternalInterface.call("mytPKBrainTick", JsonCompat.pack(obs));
                if (reply == null) { out.push(null); continue; }
                var result:Object = JsonCompat.unpack(String(reply));
                out.push({ok:result["ok"], attack:result["action"]["attack"],
                    moveX:result["action"]["moveX"], reason:result["action"]["reason"]});
            }
            _text.text = "ticks=" + out.length;
            return JsonCompat.pack(out);
        }
    }
}
