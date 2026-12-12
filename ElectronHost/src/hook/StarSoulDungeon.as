package
{
    // F4 只刷 Code/PassID=160121，不依赖名称或列表顺序，不回退到其他副本。
    public class StarSoulDungeon
    {
        public static const PASS_ID:int = 160121;

        public static function normalize(value:String):String
        {
            return value.replace(/[\s\u3000（）()【】\[\]·\-—_]/g, "");
        }

        public static function label(entry:*):String
        {
            if (!entry) return "";
            return String(entry["title"]) + " " + entry["passName"];
        }

        public static function isStory(entry:*):Boolean
        {
            if (!entry) return false;
            var pid:int = int(entry["passId"]);
            if (pid <= 0) pid = int(entry["id"]);
            return pid % 10 == 1;
        }

        public static function isTarget(entry:*):Boolean
        {
            if (!entry) return false;
            var passId:int = int(entry["passId"]);
            return (passId > 0 ? passId : int(entry["id"])) == PASS_ID;
        }

        public static function find(entries:*, model:*, canEnter:Function = null, log:Function = null):*
        {
            var direct:* = model ? model["getDataById"](PASS_ID) : null;
            if (isTarget(direct) && (canEnter == null || canEnter(direct))) return direct;
            if (entries)
            {
                for each (var e:* in entries)
                {
                    if (!isTarget(e)) continue;
                    if (log != null) log("[星魂石] 精确匹配 Code=" + PASS_ID + " entry=" + e["id"]);
                    if (canEnter == null || canEnter(e)) return e;
                }
            }
            return null;
        }
    }
}
