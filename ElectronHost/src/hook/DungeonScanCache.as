package
{
    // 副本扫描结果缓存：同一次登录内不重复遍历 AdventureModel 的组队列表。
    // 令牌取 adventureList 的引用，客户端重新加载配置后引用变化会自动失效。
    public class DungeonScanCache
    {
        private static var _token:* = undefined;
        private static var _jobs:Array = null;
        private static var _starId:int = 0;
        private static var _starName:String = "";

        private static function tokenOf(model:*):*
        {
            if (!model) return null;
            try { return model["adventureList"]; }
            catch (e:Error) { return null; }
        }

        public static function holdsJobs(model:*):Boolean
        {
            return _jobs != null && _jobs.length > 0 && _token === tokenOf(model) && _token != null;
        }

        public static function jobs():Array
        {
            return _jobs;
        }

        public static function putJobs(model:*, jobs:Array):void
        {
            _token = tokenOf(model);
            _jobs = jobs;
        }

        public static function starId():int
        {
            return _starId;
        }

        public static function starName():String
        {
            return _starName;
        }

        public static function holdsStar(model:*):Boolean
        {
            return _starId > 0 && _token === tokenOf(model) && _token != null;
        }

        public static function putStar(id:int, name:String):void
        {
            _starId = id;
            _starName = name;
        }

        public static function clearStar():void
        {
            _starId = 0;
            _starName = "";
        }

        public static function reset():void
        {
            _token = undefined;
            _jobs = null;
            _starId = 0;
            _starName = "";
        }
    }
}
