        // ================================================================
        // 协议包装：把回调挂进 signal.NetData 的协议分发表 —— Hook.as 的片段文件。
        // 由 Hook.as 中的  include "farm/ProtoBridge.as";  在编译期内联进 Hook 类。
        // ================================================================

        private function hookProto(pid:int, fn:Function):String
        {
            var ret:String = "未执行";
            try
            {
                var nd:* = def("signal.NetData");
                var dic:* = nd ? nd["g_msgDic"] : null;
                if (!dic)
                {
                    ret = "找不到signal.NetData";
                }
                else
                {
                    var orig:* = dic[pid];
                    if (orig == null)
                    {
                        dic[pid] = fn;
                        ret = "已注册";
                    }
                    else
                    {
                        dic[pid] = function(b:*):void
                        {
                            fn(b);
                            orig(b);
                        };
                        ret = "已包装";
                    }
                }
            }
            catch (err:Error)
            {
                ret = "失败:" + err.message;
            }
            return ret;
        }
