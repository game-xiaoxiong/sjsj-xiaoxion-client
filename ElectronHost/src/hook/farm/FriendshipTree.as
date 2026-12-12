        // 赠心独立阶段；由 F3 的 startGiftHearts() 启动，正常结束后交回编排器。
        private var _heartTimer:int = -1;
        private var _heartSince:int = 0;
        private var _heartAccount:int = 0;
        private var _heartFriends:Array = [];
        private var _heartIndex:int = 0;
        private var _heartFriend:*;
        private var _heartCompleted:int = 0;
        private var _heartReplies:Object = {};
        private var _heartHooks:Object = {};
        private var _heartClaimAttempted:Boolean = false;
        private var _heartBefore:int = 0;
        private var _heartClaimBefore:int = 0;
        private var _heartLogAt:int = 0;
        private var _heartVisitRetried:Boolean = false;
        private var _heartTraceTimer:int = -1;
        private static const HEART_SEND:String = "func.MieMieYear.protocal.MieMieYearSend";

        private function heartCleanup(reason:String):void
        {
            if (_heartTimer < 0) { heartReleaseHooks(); return; }
            logLine("[友谊树停止现场] " + heartContext());
            var traceManual:Boolean = reason.indexOf("超时") >= 0;
            if (_heartTimer >= 0) clearInterval(_heartTimer);
            _heartTimer = -1;
            // 超时不能把玩家留在无返回按钮的城池加载动画中。
            try
            {
                var city:* = dailyInstance("func.kingdom.other.OtherKingdomModule");
                if (_heartFriend && int(city["currentShowId"]) == int(_heartFriend["id"]))
                {
                    var tree:* = heartPanel();
                    if (tree) tree["hide"]();
                    city["closeView"]();
                    logLine("[友谊树退出城池] 已关闭本脚本打开的城池加载界面");
                }
            }
            catch (closeError:Error) { logLine("[友谊树退出异常] " + closeError.toString()); }
            if (traceManual)
            {
                logLine("[友谊树手动对照] 自动操作已停止；接下来60秒只记录回包。"
                    + "请手动查看同一好友城池并打开友谊树，便于对比；无需再次按F3。");
                _heartTraceTimer = setInterval(heartReleaseHooks, 60000);
            }
            else heartReleaseHooks();
            logLine("[友谊树结束] " + reason + "；本轮成功挂心=" + _heartCompleted);
            hudUpdate();
        }

        private function heartReleaseHooks():void
        {
            if (_heartTraceTimer >= 0) clearInterval(_heartTraceTimer);
            _heartTraceTimer = -1;
            var nd:* = def("signal.NetData");
            var dic:* = nd ? nd["g_msgDic"] : null;
            for (var pid:String in _heartHooks)
            {
                var hook:Object = _heartHooks[pid];
                if (dic && dic[int(pid)] === hook.wrapper) dic[int(pid)] = hook.original;
            }
            _heartHooks = {};
        }

        private function startGiftHearts():void
        {
            heartReleaseHooks();
            if (dailyInFight() || zcIsInRoom())
            {
                dailyStop("请先退出队伍/副本后再按 F3");
                return;
            }
            _heartAccount = int(def("data.GameData")["me"]["id"]);
            _heartFriends = []; _heartIndex = 0; _heartFriend = null;
            _heartCompleted = 0; _heartClaimAttempted = false;
            _heartReplies = {};
            logLine("[友谊树启动] 诊断版本=heart-callback-v7 账号=" + _heartAccount);
            try
            {
                for each (var pid:int in [8786,8792,8788,30467,30599]) heartHook(pid);
                heartLogNetwork("启动");
                _heartTimer = setInterval(heartTick, 300);
                heartRefresh("CHECK");
            }
            catch (err:Error)
            {
                logLine("[友谊树启动异常] " + err.toString() + " stack=" + err.getStackTrace());
                dailyStop(err.message);
            }
        }

        private function completeGiftHearts(reason:String):void
        {
            heartCleanup(reason);
            dailyAfterHearts();
        }

        private function heartState(state:String):void
        {
            logLine("[友谊树阶段] " + _dailyState + " → " + state
                + " 上阶段耗时=" + (getTimer() - _heartSince) + "ms");
            _dailyState = state;
            _heartSince = getTimer();
            _heartLogAt = _heartSince;
            hudUpdate();
        }

        private function heartSend(method:String, args:Array = null):void
        {
            var cls:* = def(HEART_SEND);
            if (!cls) throw new Error("友谊树协议未加载");
            logLine("[友谊树请求] " + method + "(" + (args || []).join(",") + ") " + heartContext());
            if (method == "getPinkBagData") cls["getPinkBagData"]();
            else throw new Error("未支持的账号查询：" + method);
            logLine("[友谊树查询调用返回] " + method + "（是否收到服务器数据以回包为准）");
        }

        private function heartRefresh(state:String):void
        {
            delete _heartReplies[8786];
            heartState(state);
            heartSend("getPinkBagData");
        }

        // 原回调正常执行，窥探后恢复 ByteArray 位置；停止时恢复原回调。
        private function heartHook(pid:int):void
        {
            var nd:* = def("signal.NetData");
            var dic:* = nd ? nd["g_msgDic"] : null;
            var original:* = dic ? dic[pid] : null;
            if (!(original is Function)) throw new Error("缺少友谊树回调 pid=" + pid);
            var size:int = 0;
            var wrapper:Function = HeartProtocolObserver.wrap(original,
                function(packet:ByteArray):Object
                {
                    size = packet.bytesAvailable;
                    var info:Object = {};
                    if (pid == 8786)
                    {
                        info.count = packet.readUnsignedInt();
                        info.flag = packet.readUnsignedInt();
                    }
                    else if (pid == 30467 || pid == 30599)
                    {
                        info.code = packet.readInt();
                        info.id = packet.readUnsignedInt();
                    }
                    else info.code = packet.readShort();
                    return info;
                },
                function(info:Object):void
                {
                    heartSafeLog((_dailyOn ? "[友谊树回包]" : "[友谊树手动对照回包]") + " pid=" + pid
                        + " 字节数=" + size + " 字段=" + heartInfo(info) + " 原生回调=完成"
                        + " 阶段=" + _dailyState + " 目标=" + (_heartFriend ? _heartFriend["id"] : 0));
                    if (!_dailyOn || !info) return;
                    if ((pid == 30467 || pid == 30599)
                        && (!_heartFriend || int(info.id) != int(_heartFriend["id"])))
                    { heartSafeLog("[友谊树忽略回包] pid=" + pid + " 玩家=" + info.id + " 非当前拜访目标"); return; }
                    _heartReplies[pid] = info;
                    if (pid == 8788)
                        heartSafeLog("[友谊树挂心结果] code=" + info.code + " 含义="
                            + (int(info.code) == 0 ? "成功" : int(info.code) == 1 ? "今天已给该玩家挂过爱心"
                                : int(info.code) == 2 ? "爱心不足" : "未知返回码"));
                    if (pid == 8792)
                        heartSafeLog("[友谊树领取结果] code=" + info.code + " 含义="
                            + (int(info.code) == 0 ? "领取成功" : int(info.code) == 1 ? "今天已经领取" : "未知返回码"));
                },
                function(error:Error, phase:String):void
                {
                    heartSafeLog("[友谊树回包异常] pid=" + pid + " 阶段=" + phase
                        + " 字节数=" + size + " " + error.toString() + " stack=" + error.getStackTrace());
                });
            _heartHooks[pid] = {original:original, wrapper:wrapper};
            dic[pid] = wrapper;
            logLine("[友谊树监听] 已安装 pid=" + pid);
        }

        private function heartTick():void
        {
            if (!_dailyOn) return;
            try
            {
                if (getTimer() - _heartLogAt >= 3000)
                {
                    _heartLogAt = getTimer();
                    logLine("[友谊树等待] " + heartContext());
                }
                var gd:* = def("data.GameData");
                if (!gd || !gd["me"] || int(gd["me"]["id"]) != _heartAccount)
                { dailyStop("账号已切换或离线"); return; }
                if (dailyInFight() || zcIsInRoom())
                { dailyStop("已进入队伍/副本"); return; }
                if (getTimer() - _heartSince > 20000)
                { dailyStop("等待服务器/界面超时，阶段=" + _dailyState + "；再次点击日常可重新检查服务器状态"); return; }
                var control:* = dailyInstance("func.MieMieYear.MieMieYearControl");
                var data:* = control["pinkBagData"];
                var reply:Object;
                var id:int = _heartFriend ? int(_heartFriend["id"]) : 0;
                switch (_dailyState)
                {
                    case "CHECK":
                        if (!_heartReplies[8786]) return;
                        logLine("[友谊树账号数据来源] 本次8786服务器回包");
                        logLine("[友谊树账号] 可领取=" + (int(data["giveBagFlag"]) == 1)
                            + " 剩余爱心=" + data["giveBagCnt"]);
                        if (int(data["giveBagFlag"]) != 1 && int(data["giveBagCnt"]) <= 0)
                        { completeGiftHearts("账号今天已领取且爱心已用完"); return; }
                        var friends:Array = gd["g_friendList"]["values"]();
                        for each (var friend:* in friends)
                            if (friend && int(friend["id"]) > 0 && int(friend["id"]) != _heartAccount)
                                _heartFriends.push(friend);
                        _heartFriends.sortOn(["intimacy","id"],
                            [Array.NUMERIC | Array.DESCENDING, Array.NUMERIC | Array.DESCENDING]);
                        logLine("[友谊树好友] 在线及离线合并，按亲密度降序，共=" + _heartFriends.length);
                        heartState("NEXT");
                        break;
                    case "NEXT":
                        if (int(data["giveBagCnt"]) <= 0 && int(data["giveBagFlag"]) != 1)
                        { completeGiftHearts("爱心已用完"); return; }
                        if (_heartIndex >= _heartFriends.length)
                        { completeGiftHearts("好友已遍历完成"); return; }
                        _heartFriend = _heartFriends[_heartIndex++];
                        id = int(_heartFriend["id"]);
                        if (data["checkGiveRecord"](id))
                        { logLine("[友谊树跳过] " + _heartFriend["name"] + " 今天已挂心"); heartState("NEXT"); return; }
                        delete _heartReplies[30467]; delete _heartReplies[30599];
                        _heartVisitRetried = false;
                        logLine("[友谊树拜访] " + _heartFriend["name"] + " id=" + id
                            + " 亲密度=" + _heartFriend["intimacy"] + " 在线=" + _heartFriend["online"]);
                        heartState("VISIT");
                        heartOpenCityNative();
                        break;
                    case "VISIT":
                        reply = _heartReplies[30467];
                        var visit:* = dailyInstance("func.kingdom.other.OtherKingdomModule");
                        if (Boolean(visit["isPlayerKingdomNotCreate"](id))
                            || (reply && int(reply.id) == id && int(reply.code) != 1))
                        {
                            logLine("[友谊树跳过] 城池不可访问，返回=" + (reply ? reply.code : "未收复城池"));
                            heartState("NEXT"); return;
                        }
                        var kingdom:* = dailyInstance("func.kingdom.PlayerKingdomControl")["getDataById"](id);
                        // currentShowId 只是请求目标；不能据此认定已进入。
                        // 以原生模型中正确玩家的城池状态(4=已收复)及实际树按钮为准。
                        if (!kingdom || !kingdom["playerData"] || int(kingdom["playerData"]["id"]) != id
                            || int(kingdom["kingdomStatus"]) != 4)
                        {
                            if (!_heartVisitRetried && getTimer() - _heartSince >= 5000)
                            {
                                _heartVisitRetried = true;
                                logLine("[友谊树城池重试] 尚无有效数据，重新执行原生好友菜单 玩家=" + id);
                                heartOpenCityNative();
                            }
                            return;
                        }
                        var view:* = heartVisitView();
                        if (!view || int(visit["currentShowId"]) != id) return;
                        // 确保异步加载的城池附属功能已绑定到当前好友的数据。
                        visit["update"](id);
                        var treeButton:DisplayObject = zcFindChildByName(view as DisplayObjectContainer, "fla_btnTree");
                        if (!treeButton || !treeButton.visible) return;
                        logLine("[友谊树城池就绪] 玩家=" + id + " 状态=" + kingdom["kingdomStatus"]
                            + " 数据及树按钮已就绪；点击原生友谊树");
                        // 由游戏原生点击处理绑定 otherKingdomData 并打开面板21。
                        treeButton.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true));
                        if (!control["otherKingdomData"] || !control["otherKingdomData"]["playerData"]
                            || int(control["otherKingdomData"]["playerData"]["id"]) != id)
                            throw new Error("友谊树原生点击未绑定当前好友，停止以避免目标错误");
                        heartState("TREE");
                        break;
                    case "TREE":
                        var panel:* = heartPanel();
                        if (!panel || !zcFindChildByName(panel as DisplayObjectContainer, "fla_btnHangRedBag")) return;
                        if (int(data["giveBagFlag"]) == 1 && !_heartClaimAttempted)
                        {
                            _heartClaimAttempted = true;
                            _heartClaimBefore = int(data["giveBagCnt"]);
                            delete _heartReplies[8792];
                            heartState("CLAIM");
                            heartClickTreeButton("fla_btnGetRedBag1", "领取账号爱心");
                        }
                        else heartHang(data, id);
                        break;
                    case "CLAIM":
                        reply = _heartReplies[8792];
                        if (!reply) return;
                        if (int(reply.code) != 0 && int(reply.code) != 1)
                        { dailyStop("领取失败，返回=" + reply.code); return; }
                        if (int(reply.code) == 0) heartDismissClaim();
                        heartRefresh("CLAIM_REFRESH");
                        break;
                    case "CLAIM_REFRESH":
                        // 原生界面的服务器推送可能早于主动查询返回；模型已发生
                        // 可验证变化时无需为额外8785查询继续阻塞。
                        if (!_heartReplies[8786] && (int(data["giveBagFlag"]) == 1
                            || (int(_heartReplies[8792].code) == 0 && int(data["giveBagCnt"]) <= _heartClaimBefore))) return;
                        if (int(data["giveBagFlag"]) == 1)
                        { dailyStop("领取状态尚未确认，请稍后重新启动"); return; }
                        heartHang(data, id);
                        break;
                    case "HANG":
                        reply = _heartReplies[8788];
                        if (!reply) return;
                        if (int(reply.code) == 0)
                        {
                            _heartCompleted++;
                            logLine("[友谊树成功] 已给 " + _heartFriend["name"] + " 挂上爱心");
                        }
                        else if (int(reply.code) != 1 && int(reply.code) != 2)
                        { dailyStop("挂心失败，返回=" + reply.code); return; }
                        if (int(reply.code) == 2) { completeGiftHearts("服务器提示爱心不足"); return; }
                        if (int(reply.code) == 1)
                        {
                            var existingTree:* = heartPanel();
                            if (existingTree) existingTree["hide"]();
                            heartState("NEXT"); return;
                        }
                        heartRefresh("HANG_REFRESH");
                        break;
                    case "HANG_REFRESH":
                        if (!_heartReplies[8786] && (!data["checkGiveRecord"](id)
                            || int(data["giveBagCnt"]) >= _heartBefore)) return;
                        // 不用本地扣数代替服务器确认，防止刷新延迟造成重复赠送。
                        reply = _heartReplies[8788];
                        if (int(reply.code) == 0 && (!data["checkGiveRecord"](id)
                            || int(data["giveBagCnt"]) >= _heartBefore))
                        { dailyStop("挂心成功但账号数据尚未同步，请稍后重新启动"); return; }
                        if (int(reply.code) == 2)
                        { completeGiftHearts("服务器提示爱心不足"); return; }
                        var tree:* = heartPanel();
                        if (tree) tree["hide"]();
                        heartState("NEXT");
                        break;
                }
            }
            catch (err:Error)
            {
                logLine("[友谊树异常] " + err.toString() + " stack=" + err.getStackTrace());
                dailyStop("阶段=" + _dailyState + " " + err.message);
            }
        }

        private function heartContext():String
        {
            var text:String = "阶段=" + _dailyState + " 已等待=" + (getTimer() - _heartSince) + "ms"
                + " 目标=" + (_heartFriend ? _heartFriend["name"] + "(" + _heartFriend["id"] + ")" : "无")
                + " 进度=" + _heartIndex + "/" + _heartFriends.length;
            try
            {
                var data:* = dailyInstance("func.MieMieYear.MieMieYearControl")["pinkBagData"];
                text += " 剩余爱心=" + data["giveBagCnt"] + " 领取标记=" + data["giveBagFlag"]
                    + " 已给目标挂心=" + (_heartFriend ? data["checkGiveRecord"](int(_heartFriend["id"])) : "无目标");
                var panel:* = heartPanel();
                text += " 树面板=" + Boolean(panel) + " 挂心按钮="
                    + Boolean(panel && zcFindChildByName(panel as DisplayObjectContainer, "fla_btnHangRedBag"));
                var other:* = dailyInstance("func.kingdom.other.OtherKingdomModule");
                text += " 当前城池=" + other["currentShowId"];
                var kingdom:* = _heartFriend ? dailyInstance("func.kingdom.PlayerKingdomControl")["getDataById"](int(_heartFriend["id"])) : null;
                var view:* = heartVisitView();
                text += " 城池数据=" + Boolean(kingdom)
                    + " 城池玩家=" + (kingdom && kingdom["playerData"] ? kingdom["playerData"]["id"] : "无")
                    + " 城池状态=" + (kingdom ? kingdom["kingdomStatus"] : "无")
                    + " 城池界面=" + Boolean(view) + " 城池树按钮="
                    + Boolean(view && zcFindChildByName(view as DisplayObjectContainer, "fla_btnTree"));
                var network:* = dailyInstance("control.net.NetGameControl");
                text += " 游戏连接=" + network["isConnected"] + " 已断开=" + network["isDisconect"];
                var nd:* = def("signal.NetData");
                text += " 回包监听=";
                for (var key:String in _heartHooks)
                    text += key + ":" + (nd["g_msgDic"][int(key)] === _heartHooks[key].wrapper ? "正常" : "已被替换") + ",";
            }
            catch (err:Error) { text += " 现场读取异常=" + err.toString(); }
            text += " 已收回包=";
            for (var pid:String in _heartReplies) text += pid + ":" + heartInfo(_heartReplies[pid]) + ";";
            return text;
        }

        // SWF version 11 不可访问 Flash Player 11 才引入的原生 JSON API。
        private function heartInfo(info:Object):String
        {
            return HeartProtocolObserver.format(info);
        }

        private function heartSafeLog(message:String):void
        {
            try { logLine(message); }
            catch (ignored:Error) { }
        }

        private function heartHang(data:*, id:int):void
        {
            if (int(data["giveBagCnt"]) <= 0) { completeGiftHearts("爱心已用完"); return; }
            if (data["checkGiveRecord"](id)) { heartState("NEXT"); return; }
            _heartBefore = int(data["giveBagCnt"]);
            delete _heartReplies[8788];
            heartState("HANG");
            heartClickTreeButton("fla_btnHangRedBag", "给玩家" + id + "挂心");
        }

        private function heartOpenCityNative():void
        {
            var player:* = _heartFriend["getPlayerData"]();
            player["name"] = _heartFriend["name"];
            heartLogNetwork("查看城池前");
            logLine("[友谊树原生菜单] region=5 action=28 玩家=" + player["name"]
                + " id=" + player["id"] + " rid=" + player["rid"]
                + " online=" + player["online"] + " classID=" + player["classID"]
                + " level=" + player["level"] + " sex=" + player["sex"]);
            var other:* = dailyInstance("func.kingdom.other.OtherKingdomModule");
            if (int(other["currentShowId"]) == int(player["id"])) other["closeView"]();
            var options:* = dailyInstance("ui.options.OptionsControl");
            options["showList"](5, player);
            var cls:* = def("ui.options.OptionsDisplay");
            var menu:* = cls ? zcFindChild(stage, cls) : null;
            var item:DisplayObject = menu ? zcFindChildByName(menu as DisplayObjectContainer, "28") : null;
            if (!(item is TextField))
            {
                options["hideList"]();
                throw new Error("好友原生菜单未提供查看城池(action=28)，停止访问");
            }
            // 同手动点击：stage捕获监听识别菜单TextField，先hideList再selectItemHandler(28)。
            item.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true));
            logLine("[友谊树原生菜单返回] 当前城池=" + other["currentShowId"]
                + "（仅代表入口已调用，等待实际城池数据）");
        }

        private function heartClickTreeButton(name:String, action:String):void
        {
            var panel:* = heartPanel();
            var button:DisplayObject = panel ? zcFindChildByName(panel as DisplayObjectContainer, name) : null;
            if (!button || !button.visible || !panel["isPopUp"])
                throw new Error("原生友谊树按钮不可用：" + name);
            if (button is flash.display.InteractiveObject && !flash.display.InteractiveObject(button).mouseEnabled)
                throw new Error("原生友谊树按钮已禁用：" + name);
            heartLogNetwork(action + "前");
            logLine("[友谊树原生按钮] " + action + " name=" + name);
            button.dispatchEvent(new MouseEvent(MouseEvent.CLICK, true));
        }

        private function heartLogNetwork(action:String):void
        {
            var send:* = def("net.SendData");
            var active:* = dailyInstance("control.net.NetGameControl");
            var bound:* = send ? send["g_netGame"] : null;
            var host:String;
            try { host = String(active["getGameHost"]()); }
            catch (err:Error) { host = "读取失败：" + err.toString(); }
            logLine("[友谊树真实发送器] " + action
                + " sender=" + (bound ? getQualifiedClassName(bound) : "null")
                + " 与活动控制器一致=" + (bound === active)
                + " host=" + host + " delay=" + def("control.net.NetGameControl")["delay_const"]);
        }

        private function heartPanel():*
        {
            var cls:* = def("func.MieMieYear.ui.MieMieYearRedBagHang");
            return cls ? zcFindChild(stage, cls) : null;
        }

        private function heartVisitView():*
        {
            var cls:* = def("func.kingdom.other.OtherKingdomView");
            return cls ? zcFindChild(stage, cls) : null;
        }

        private function heartDismissClaim():void
        {
            var cls:* = def("ui.prompt.BasicPrompt");
            var prompt:* = cls ? zcFindChild(stage, cls) : null;
            var message:* = prompt ? prompt["promptMessage"] : null;
            if (message && String(message["content"]) == "领取完成") prompt["windowClose"]();
        }

        // 其他脚本使用的公共运行时辅助，以及手动采集的结算监听。
        private function dailyDeactivate(e:Event):void
        {
            _heldKeys = {}; _demoFocused = false; _demoHeld = {};
            _demoEvents = []; _demoSegment++;
            // 失焦后 KEY_UP 不再派发：清掉 J 连段的物理按住记录，否则重新聚焦后会
            // 误判玩家仍按住 J 而无限连发（虚拟按住不受影响，挂机照跑）。
            if (_jChain) _jChain.clearPhysical();
        }

        private function dailyInstance(name:String):*
        {
            var cls:* = def(name);
            if (!cls) throw new Error("模块未加载：" + name);
            return cls["getInstance"]();
        }

        private function dailyInFight():Boolean
        {
            var cfg:* = def("cfg.staticCFG");
            return cfg && int(cfg["currentFightArea"]) != 0;
        }

        private var _demoFinishHooks:Object = {};
        private function dailyHook(pid:int):void
        {
            if (_demoFinishHooks[pid]) return;
            var nd:* = def("signal.NetData");
            var dic:* = nd ? nd["g_msgDic"] : null;
            var original:* = dic ? dic[pid] : null;
            if (!(original is Function)) return;
            dic[pid] = function(b:*):void
            {
                var result:int = -1;
                var pos:uint = b["position"];
                try
                {
                    if (_demoOn && pid == 5387) result = int(b["readByte"]());
                    if (_demoOn && pid == 5451) result = 1;
                }
                finally { b["position"] = pos; }
                original(b);
                if (_demoOn && result >= 0) demoFinish(result == 0 ? "failed" : "success", String(pid));
            };
            _demoFinishHooks[pid] = true;
        }
