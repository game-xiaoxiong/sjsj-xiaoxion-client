        // ================================================================
        // 协议抓包 v4 —— 重建离线 stub 的真实帧采集。
        //
        // ===== 前三版为什么失败（2026-11-12 实测，见 PROBE 输出）=====
        // v1 包装 SocketsBuffControl 实例方法：`inst["addData"] = fn` 抛
        //   `ReferenceError #1056`（sealed 实例不可新增属性），而 `_netcapWrapDone = true`
        //   在赋值**之前**就置位 → 一次失败即永久静默放弃，日志只剩「等待...」。
        // v2 给 FlSocket 挂 socketReadData 监听、用 `ctrl["m_gameSocket"]` 读 socket：
        //   `ReferenceError #1069` —— AS3 private 是真命名空间隔离，
        //   `obj["name"]` 动态属性查找只走 public 命名空间，读不到 private 字段。
        // v3 包装 PacketBuffer.prototype.getPackets：`prototype keys=0`、
        //   `prototype.getPackets=undefined` —— AVM2 中实例方法是 **class trait**，
        //   不落在 `Class.prototype` 上，prototype 打补丁对方法无效。
        //   （连带结论：SecretShopExploit 的 `proto["updateItem"] = fn` 同样不会生效，
        //     它只证明赋值没抛异常，实例查找会先命中 trait 而忽略 prototype。）
        //
        // ===== v4 拦截点：NetData.g_msgDic 的**值** =====
        // 调用链（反编译实证）：
        //   AbsGateway.Callback(ba) → proto = ba.readUnsignedShort()
        //     → NetData.g_msgDic[proto](ba)              ← 本层拦截
        //     → 各 CallbackReceiver → ... → SocketsBuffControl / UI
        //
        // 探针实测：`g_msgDic` 是**普通动态 Object**（`type=object`），
        //   `entries=1319 nonFn=0 sample=0:function 36865:function 36866:function`。
        //   动态 Object 的属性可自由赋值 —— 这是唯一被证实可行的入口。
        //   （旧 STATUS 记录的「1319 个 entry 但值不是 plain Function，包装 0 个」
        //     与实测不符，属误判。）
        //
        // 包一层后原实现照常执行（`orig.apply(this, arguments)`），游戏行为不变。
        // 未注册的协议号走 AbsGateway.Callback 的 else 分支（客户端本就不处理），
        // 离线 stub 无需下发，故不必覆盖。
        //
        // 明文：NetGameControl.encrypt/decrypt 是**空函数**，NetLoginControl/
        //   NetChatControl 直接复用它 —— 链路上没有加解密，Callback 处即明文。
        //
        // 通过 POST /www_sjsj/myt/hook-log 上报（swf-proxy 写 hook-log-<port>.txt）。
        // 由 Hook.as include "farm/NetCapture.as"; 内联进 Hook 类。
        // ================================================================

        // 2026-11-29 卡顿优化：抓包默认关闭。
        // 每个热点回包都做全量 hex 转换 + 独立 HTTP POST，多开时按窗口数叠加，
        // 并汇入代理主进程的 hook-log 写入。需要抓包时用 mytNetcapToggle() 开启。
        private var _netcapEnabled:Boolean = false;
        private var _netcapTimer:int = -1;
        private var _netcapOrigFn:Object = {};      // proto字符串 -> 原始 handler（关闭时还原）

        private var _netcapStarted:Boolean = false;
        private var _netcapTries:int = 0;
        private var _netcapLastDiagStep:int = 0;
        private var _netcapLoggers:Array = [];
        private var _netcapSeen:Object = {};        // proto -> true（首次出现已记录）
        private var _netcapSaid:Object = {};        // 诊断串 -> true（同因只报一次）
        private var _netcapWrapFn:Object = {};      // proto字符串 -> 我们的 wrapper
        private var _netcapPkts:int = 0;
        private var _netcapWrapped:int = 0;
        private var _netcapDicCount:int = 0;
        private var _netcapAllDone:Boolean = false;
        private var _netcapReported:Boolean = false;
        private var _netcapCleanTicks:int = 0;

        // 关注协议：每次出现都记全量 hex（其余协议仅首次、且只取前 128B）。
        // 277=SPT_SNAPSHOT：在 PacketBuffer.getPackets 里就被拆成子包并改写子协议号，
        //   到 Callback 层不会出现 277 本身，列着无害。
        // 36874/36877/36878 是 ping，不进 hot 以免刷屏。
        private var _netcapHot:Object = {
            "277": true,
            "512": true, "774": true, "520": true, "522": true, "523": true,
            "769": true, "791": true, "804": true, "805": true, "5419": true, "303": true,
            "1024": true, "1025": true, "1026": true, "1067": true, "1068": true, "1069": true,
            "1033": true, "1036": true, "1039": true, "1110": true,
            "5432": true, "5429": true, "5438": true, "5433": true
        };

        private function netcapStart():void
        {
            if (!_netcapEnabled) return;
            if (_netcapStarted) return;
            _netcapStarted = true;
            // 游戏本体 SWF 异步加载（BootLoader loadBytes），类定义晚于 hook 出现；
            // 另外模块可能在进主城后才补注册协议，所以持续轮询（装全后自动降频）。
            _netcapTimer = setInterval(netcapTry, 100);
            netcapPost("netcap v4 started, scanning NetData.g_msgDic ...");
        }

        // JS 侧 mytNetcapToggle() 调用；返回切换后的开关状态。
        public function netcapToggle():Boolean
        {
            _netcapEnabled = !_netcapEnabled;
            if (_netcapEnabled)
            {
                netcapStart();
            }
            else
            {
                if (_netcapTimer >= 0) { clearInterval(_netcapTimer); _netcapTimer = -1; }
                // 还原 g_msgDic，彻底去掉每包一层 wrapper 的开销
                try
                {
                    var nd:* = def("signal.NetData");
                    var dic:* = nd ? nd["g_msgDic"] : null;
                    if (dic)
                    {
                        for (var key:String in _netcapOrigFn)
                        {
                            if (dic[key] === _netcapWrapFn[key]) dic[key] = _netcapOrigFn[key];
                        }
                    }
                }
                catch (e:Error) { }
                _netcapStarted = false;
                _netcapAllDone = false;
                _netcapWrapFn = {};
                _netcapOrigFn = {};
                _netcapSeen = {};
                _netcapPkts = 0;
                _netcapWrapped = 0;
                _netcapReported = false;
            }
            return _netcapEnabled;
        }

        // —— 诊断：同一原因只报一次；每 500 次（≈50s）无条件报一次进度 ——
        private function netcapDiag(msg:String, force:Boolean):void
        {
            if (!force)
            {
                if (_netcapSaid[msg] === true) return;
                _netcapSaid[msg] = true;
            }
            netcapPost("[diag] try=" + _netcapTries + " wrapped=" + _netcapWrapped
                + "/" + _netcapDicCount + " pkts=" + _netcapPkts + " " + msg);
        }

        private function netcapTry():void
        {
            if (!_netcapEnabled) return;
            _netcapTries++;
            // 已装全后降到 5s 一次：只为兜住重连时 g_msgDic 被整体重建
            if (_netcapAllDone && (_netcapTries % 50) != 0) return;

            var progress:Boolean = (_netcapTries - _netcapLastDiagStep) >= 500;
            if (progress) _netcapLastDiagStep = _netcapTries;
            netcapWrapDic(progress);
        }

        // —— 主路：遍历 g_msgDic，把每个 handler 换成「先观察、再调原实现」的 wrapper ——
        private function netcapWrapDic(progress:Boolean):void
        {
            try
            {
                var nd:* = def("signal.NetData");
                if (!nd) { netcapDiag("def(signal.NetData)=null (class not loaded yet)", progress); return; }

                var dic:* = null;
                try { dic = nd["g_msgDic"]; }
                catch (e0:Error) { netcapDiag("read g_msgDic threw " + e0.toString(), false); return; }
                if (dic == null) { netcapDiag("g_msgDic is null", progress); return; }

                var total:int = 0;
                var wrappedNow:int = 0;
                var failKey:String = "";

                // 注意：AS3 的 var 是函数作用域，闭包不能直接捕获循环变量 k，
                // 必须经 netcapMakeWrap(protoId, orig) 用参数绑定。
                for (var k:String in dic)
                {
                    total++;
                    var cur:* = dic[k];
                    if (!(cur is Function)) continue;
                    if (_netcapWrapFn[k] === cur) { wrappedNow++; continue; } // 已是我们的 wrapper
                    try
                    {
                        var w:Function = netcapMakeWrap(int(k), cur as Function);
                        dic[k] = w;
                        _netcapOrigFn[k] = cur;
                        _netcapWrapFn[k] = w;
                        wrappedNow++;
                    }
                    catch (e1:Error)
                    {
                        if (failKey == "") failKey = k + ":" + e1.toString();
                    }
                }

                var changed:Boolean = (total != _netcapDicCount) || (wrappedNow != _netcapWrapped);
                _netcapDicCount = total;
                _netcapWrapped = wrappedNow;
                if (failKey != "") netcapDiag("assign g_msgDic[] threw at " + failKey, false);

                if (changed) _netcapCleanTicks = 0;

                if (!_netcapReported && wrappedNow > 0)
                {
                    _netcapReported = true;
                    netcapPost("wrapped g_msgDic handlers OK: " + wrappedNow + "/" + total);
                }

                // 连续 30 次（≈3s）无变化且全包装完毕 → 认为装全，之后降频
                if (!_netcapAllDone && wrappedNow > 0 && wrappedNow == total)
                {
                    _netcapCleanTicks++;
                    if (_netcapCleanTicks >= 30)
                    {
                        _netcapAllDone = true;
                        netcapPost("all handlers wrapped: " + wrappedNow + "/" + total
                            + " (polling slowed to 5s for reconnect re-register)");
                    }
                }
            }
            catch (e:Error)
            {
                netcapDiag("wrapDic threw " + e.toString(), false);
            }
        }

        // 用参数绑定 proto/orig，避免 AS3 循环闭包捕获同一个 k
        private function netcapMakeWrap(protoId:int, orig:Function):Function
        {
            var w:Function = function(ba:*):void
            {
                // 先观察再交还原实现；观察异常绝不外泄，否则会打断游戏协议处理
                try { netcapObserve(protoId, ba); }
                catch (e:Error) { }
                orig.apply(this, arguments);
            };
            return w;
        }

        // —— 帧观察 ——
        // ba 进来时 position 已被 AbsGateway.Callback 推到 2（读掉了 u16 proto），
        // 我们归 0 重读 proto+payload，观察完把 position 还原，不影响原实现。
        private function netcapObserve(protoId:int, ba:*):void
        {
            if (ba == null) return;
            var pos:uint = 0;
            try
            {
                pos = ba.position;
                ba.position = 0;
                var n:int = ba.bytesAvailable;
                if (n < 2) { ba.position = pos; return; }

                var readProto:int = ba.readUnsignedShort();
                var payloadLen:int = n - 2;
                var ps:String = String(protoId);
                var hot:Boolean = (_netcapHot[ps] === true);
                var first:Boolean = (_netcapSeen[ps] === undefined);
                if (first) _netcapSeen[ps] = true;

                var cap:int = -1;
                if (hot) cap = 65536;                      // 关注协议：全量（1068 实测 18330B）
                else if (first) cap = 4096;
                if (cap < 0) { ba.position = pos; return; }   // 非关注且已记过
                if (cap > payloadLen) cap = payloadLen;

                var hex:String = "";
                if (cap > 0)
                {
                    var bytes:ByteArray = new ByteArray();
                    ba.readBytes(bytes, 0, cap);
                    var hx:Array = [];
                    for (var i:int = 0; i < cap; i++)
                    {
                        var b:int = bytes[i] & 0xff;
                        hx.push(b < 16 ? "0" + b.toString(16) : b.toString(16));
                    }
                    hex = hx.join("");
                    if (payloadLen > cap) hex += "...(" + payloadLen + "B total)";
                }
                _netcapPkts++;
                var tag:String = (readProto == protoId) ? "" : (" (dic=" + protoId + ")");
                netcapPost("proto=" + readProto + " len=" + n + " hex=" + hex + tag);
            }
            catch (e:Error) { netcapDiag("observe threw " + e.toString(), false); }
            finally { try { ba.position = pos; } catch (e2:Error) { } }
        }

        // POST 到本地 hook-log 端点（swf-proxy 写 src/hook/dist/hook-log-<port>.txt）
        private function netcapPost(msg:String):void
        {
            if (!_netcapEnabled) return;
            try
            {
                var req:URLRequest = new URLRequest("/www_sjsj/myt/hook-log");
                req.method = URLRequestMethod.POST;
                req.contentType = "text/plain; charset=utf-8";
                req.data = "[netcap] " + getTimer() + "ms " + msg + "\n";
                var loader:URLLoader = new URLLoader();
                _netcapLoggers.push(loader);
                if (_netcapLoggers.length > 60) _netcapLoggers.shift();
                loader.addEventListener(Event.COMPLETE, netcapLogDone);
                loader.addEventListener(IOErrorEvent.IO_ERROR, netcapLogDone);
                loader.load(req);
            }
            catch (e:Error)
            {
                // 忽略：日志失败不影响抓包
            }
        }

        private function netcapLogDone(e:Event):void
        {
            var idx:int = _netcapLoggers.indexOf(e.target);
            if (idx >= 0) _netcapLoggers.splice(idx, 1);
        }
