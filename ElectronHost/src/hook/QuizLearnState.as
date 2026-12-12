package
{
    // One in-flight acknowledgement per question; late attempts cannot unlock the next one.
    public class QuizLearnState
    {
        private static const MAX_ATTEMPTS:int = 3;
        private static const ACK_TIMEOUT_MS:int = 6500;
        private static const RETRY_MS:int = 1000;
        private var _baseId:String = "";
        private var _id:String = "";
        private var _attempts:int = 0;
        private var _sentAt:int = 0;
        private var _retryAt:int = 0;
        private var _pending:Boolean = false;
        private var _saved:Boolean = false;
        private var _error:String = "";

        public function QuizLearnState() { }

        public function reset(baseId:String):void
        {
            _baseId = baseId;
            _id = "";
            _attempts = 0;
            _sentAt = 0;
            _retryAt = 0;
            _pending = false;
            _saved = false;
            _error = "";
        }

        public function next(now:int):String
        {
            if (_pending && now - _sentAt >= ACK_TIMEOUT_MS)
                reject(_id, "写入确认超时（未收到可解析的SWF回调）", now);
            if (!_baseId || _saved || _pending || exhausted || now < _retryAt) return "";
            _attempts++;
            _id = _baseId + "-" + _attempts;
            _sentAt = now;
            _pending = true;
            return _id;
        }

        public function accept(id:String, result:Object, now:int):Boolean
        {
            if (!_pending || id != _id) return false;
            if (result && result["ok"] === true)
            {
                _saved = true;
                _pending = false;
                _error = "";
            }
            else reject(id, String(result && result["error"] || "写库失败"), now);
            return true;
        }

        public function reject(id:String, reason:String, now:int):void
        {
            if (!_pending || id != _id) return;
            _pending = false;
            _error = reason;
            _retryAt = now + RETRY_MS;
        }

        public function get saved():Boolean { return _saved; }
        public function get exhausted():Boolean { return !_saved && !_pending && _attempts >= MAX_ATTEMPTS; }
        public function get error():String { return _error; }
        public function get attempts():int { return _attempts; }
    }
}
