package
{
    import flash.events.Event;
    import flash.events.IOErrorEvent;
    import flash.events.ProgressEvent;
    import flash.events.SecurityErrorEvent;
    import flash.net.Socket;
    import flash.system.Security;
    import flash.utils.ByteArray;
    import flash.utils.getTimer;
    import flash.utils.setInterval;

    // 常驻TCP通道：4字节大端长度 + UTF-8 XML，支持拆包、粘包、请求ID和超时。
    public class LocalBattleLink
    {
        private var _socket:Socket;
        private var _connecting:Boolean = false;
        private var _connectAt:int = 0;
        private var _retryAt:int = 0;
        private var _next:uint = 0;
        private var _size:uint = 0;
        private var _pending:Object = {};
        private var _timer:int = -1;
        public var lastError:String = "";

        public function LocalBattleLink()
        {
        }

        public function get ready():Boolean
        {
            if (_timer < 0) _timer = setInterval(poll, 100);
            if (_socket && _socket.connected) return true;
            if (!_connecting && getTimer() >= _retryAt)
            {
                try
                {
                    Security.loadPolicyFile("xmlsocket://127.0.0.1:8767");
                    _socket = new Socket();
                    _socket.addEventListener(Event.CONNECT, connected);
                    _socket.addEventListener(Event.CLOSE, closed);
                    _socket.addEventListener(ProgressEvent.SOCKET_DATA, received);
                    _socket.addEventListener(IOErrorEvent.IO_ERROR, failed);
                    _socket.addEventListener(SecurityErrorEvent.SECURITY_ERROR, failed);
                    _connecting = true; _connectAt = getTimer(); _size = 0;
                    _socket.connect("127.0.0.1", 8767);
                }
                catch (err:Error) { disconnect(err.message); }
            }
            return false;
        }

        // 状态查询不隐式重连；F11 关闭后不再探测战斗端口。
        public function get connectedNow():Boolean
        {
            return _socket != null && _socket.connected;
        }

        public function beginConnect():void
        {
            lastError = "";
            _retryAt = 0;
            var started:Boolean = ready;
        }

        public function request(route:String, payload:XML, complete:Function, error:Function, timeout:int = 1200):uint
        {
            if (!ready) return 0;
            var id:uint = ++_next;
            if (id == 0) id = ++_next;
            var root:XML = <request/>;
            root.@id = id; root.@route = route;
            root.appendChild(payload.copy());
            var body:ByteArray = new ByteArray();
            body.writeUTFBytes(root.toXMLString());
            if (body.length == 0 || body.length > 131072) { error("请求超过长度限制"); return 0; }
            var frame:ByteArray = new ByteArray();
            frame.writeUnsignedInt(body.length); frame.writeBytes(body);
            _pending[id] = {complete:complete, error:error, until:getTimer() + timeout};
            try { _socket.writeBytes(frame); _socket.flush(); }
            catch (err:Error) { disconnect(err.message); return 0; }
            return id;
        }

        public function cancel(id:uint):void
        {
            delete _pending[id];
        }

        private function connected(e:Event):void
        {
            if (e.target != _socket) return;
            _connecting = false; lastError = "";
        }

        private function closed(e:Event):void
        {
            if (e.target == _socket) disconnect("本地Socket已断开");
        }

        private function failed(e:Event):void
        {
            if (e.target == _socket) disconnect(e.toString());
        }

        private function received(e:ProgressEvent):void
        {
            if (e.target != _socket) return;
            try
            {
                while (_socket && _socket.connected)
                {
                    if (_size == 0)
                    {
                        if (_socket.bytesAvailable < 4) return;
                        _size = _socket.readUnsignedInt();
                        if (_size == 0 || _size > 131072) throw new Error("非法Socket帧长度");
                    }
                    if (_socket.bytesAvailable < _size) return;
                    var response:XML = new XML(_socket.readUTFBytes(_size));
                    _size = 0;
                    if (response.name() != "response") throw new Error("非法Socket响应");
                    var id:uint = uint(response.@id);
                    var callback:Object = _pending[id];
                    if (!callback) continue; // 已取消/超时的旧响应。
                    delete _pending[id];
                    if (int(response.@status) != 200) callback.error("本地服务返回 " + response.@status);
                    else if (response.children().length()) callback.complete(XML(response.children()[0]));
                    else callback.error("空Socket响应");
                }
            }
            catch (err:Error) { disconnect(err.message); }
        }

        private function poll():void
        {
            var now:int = getTimer();
            if (_connecting && now - _connectAt > 3000) disconnect("本地Socket连接超时");
            for (var id:String in _pending)
            {
                var callback:Object = _pending[id];
                if (now >= int(callback.until))
                {
                    delete _pending[id];
                    callback.error("本地Socket请求超时");
                }
            }
        }

        private function disconnect(reason:String):void
        {
            var old:Socket = _socket;
            _socket = null; _connecting = false; _size = 0;
            _retryAt = getTimer() + 1000; lastError = reason;
            if (old)
            {
                old.removeEventListener(Event.CONNECT, connected);
                old.removeEventListener(Event.CLOSE, closed);
                old.removeEventListener(ProgressEvent.SOCKET_DATA, received);
                old.removeEventListener(IOErrorEvent.IO_ERROR, failed);
                old.removeEventListener(SecurityErrorEvent.SECURITY_ERROR, failed);
                try { old.close(); } catch (ignored:Error) {}
            }
            var callbacks:Object = _pending;
            _pending = {};
            for each (var callback:Object in callbacks) callback.error(reason);
        }
    }
}
