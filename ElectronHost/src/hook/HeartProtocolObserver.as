package
{
    import flash.utils.ByteArray;

    // 观察协议不能改变游戏回包的位置，也不能让日志异常打断原回调/后续包。
    public final class HeartProtocolObserver
    {
        public static function wrap(original:Function, inspect:Function,
            observe:Function, report:Function):Function
        {
            return function(value:*):void
            {
                var packet:ByteArray = value as ByteArray;
                if (!packet) { original(value); return; }
                var position:uint = packet.position;
                var info:Object = null;
                try { info = inspect(packet); }
                catch (inspectError:Error) { reportSafely(report, inspectError, "解析"); }
                finally { packet.position = position; }

                try { original(value); }
                catch (originalError:Error)
                {
                    reportSafely(report, originalError, "原生回调");
                    throw originalError;
                }

                try { observe(info); }
                catch (observeError:Error) { reportSafely(report, observeError, "观察/日志"); }
            };
        }

        public static function format(info:Object):String
        {
            if (!info) return "解析失败";
            var fields:Array = [];
            for (var key:String in info) fields.push(key + "=" + String(info[key]));
            return "{" + fields.join(",") + "}";
        }

        private static function reportSafely(report:Function, error:Error, phase:String):void
        {
            if (report == null) return;
            try { report(error, phase); }
            catch (ignored:Error) { }
        }
    }
}
