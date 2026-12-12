        // ================================================================
        // 全局隐藏"点击这里 返回神将世界哦！！"引导遮罩。
        // 原逻辑在 mythkF9.as:628-689，只有神话卡脚本运行时才扫描；
        // 这里提炼成常驻模块，由 Hook.tickJChain() 每 40ms 调用、内部
        // 700ms 节流。只隐藏包含指定文字的 TextField 的最近小容器
        // （最多向上 3 层、每层子节点<=4），避免误关整个界面。
        //
        // 注意：实测当前选服/主城里的那块黄色提示是画死在 MovieClip
        // 里的矢量文字，不是 TextField，因此本扫描命中不到它；
        // 它属于游戏资源内部绘制，源码层没有可调用的隐藏开关。
        // ================================================================

        private var _guideGlobalScanAt:int = 0;

        private function killGuideOverlayGlobal(now:int):void
        {
            if (now < _guideGlobalScanAt) return;
            _guideGlobalScanAt = now + 700;
            try { scanGuideGlobal(stage, 0); }
            catch (e:Error) { }
        }

        private function scanGuideGlobal(node:DisplayObject, depth:int):void
        {
            if (depth > 12 || !node) return;
            if (node is TextField)
            {
                var txt:String = (node as TextField).text;
                if (txt && (txt.indexOf("返回神将世界") >= 0 || txt.indexOf("神将世界哦") >= 0))
                {
                    var target:DisplayObject = node;
                    var steps:int = 0;
                    while (steps < 3)
                    {
                        var p:DisplayObjectContainer = target.parent as DisplayObjectContainer;
                        if (!p || p == stage || p.numChildren > 4) break;
                        target = p;
                        steps++;
                    }
                    if (target.visible && target.parent != null)
                    {
                        target.visible = false;
                        logLine("[引导遮罩] 已隐藏『点击这里 返回神将世界哦！！』遮罩");
                    }
                    return;
                }
            }
            var c:DisplayObjectContainer = node as DisplayObjectContainer;
            if (c)
            {
                for (var i:int = 0; i < c.numChildren; i++)
                {
                    scanGuideGlobal(c.getChildAt(i), depth + 1);
                }
            }
        }
