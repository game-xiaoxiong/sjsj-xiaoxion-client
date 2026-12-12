# Flash 运行时与答题回写优化评估

核查日期：2026-12-02。本文区分已实测的问题、代码层面的建议、尚未对本游戏验证的迁移路线。

## 1. 1065 的根因与本次修复

当前构建目标为 `-swf-version=11`。在项目自带 Electron 11.5.0 / PPAPI Flash 插件中，离线测试**分别复现**了原生 `JSON.stringify` 和 `JSON.parse` 的 `ReferenceError #1065`。所以它不是本地 JSON 向量文件的数据库错误码，也不能靠换目录或重试解决。

旧路径只给发送时的 stringify 加兜底，接收确认仍调用原生 parse。因此可能出现：主进程已经完成 `knowledge.learn.saved`，但 Hook 没有设置 `quizLearned`，一直等确认。必须分别查看“写盘成功”和“Hook确认成功”，不能根据界面停住就判断数据没写入。

本次修改：

- `JsonCompat.as` 提供不依赖原生 JSON 的编解码，日常任务和 PK 共用；不升级 SWF 目标、不改变旧游戏执行语义。
- 实测还发现特殊字符串经过 Pepper `ExternalInterface` 时出现 `Invalid or unexpected token` / `Failed conversion between PP_Var and V8 value`。新 Hook 使用 `myt-json-v1:` + URI 编码封套，保证跨边界的正文是 ASCII；JS 接受旧的单参/三参纯 JSON 请求，对旧请求继续返回纯 JSON。
- 同题最多尝试 3 次，仅有一个当前等待的确认，每次 requestId 独立；失败退避 1 秒。JS learn 等待预算 5 秒，Hook 的丢回调看门狗为 6.5 秒。超时只代表未确认，不代表磁盘回滚；重试复用现有指纹 upsert，不重复增条目。
- 只有匹配当前请求的成功结果才能解锁下一题。最终失败记录“答题未完成：答案未确认保存”，停止该答题阶段，不再无限卡在最后一题，不报答题成功。
- 成功/失败后移除超时计时器；不再每 200ms 打印“已提交，不重复发送”。缺失、抛错、拒绝的 SWF 回调可见。
- 保持只有服务端正确答案进入学习记录，保留现有向量格式、模型配置和原子临时文件替换，没有清空现有题库。

### 排查顺序

1. Hook 日志：`server-answer`（服务器正确选项已到达）。
2. `%TEMP%/maiyatang_ai_daily.log`：`knowledge.learn.start` → `knowledge.learn.saved` 或 `knowledge.learn.error`。
3. 同一 requestId：`learn-result kind=quiz ... ok=true` 与 JS `swfAck=true`。
4. 判题后至少 3 秒并且确认成功，再请求下一题。最后一题同样等待确认。

`knowledge.learn.saved` 有、`swfAck` 没有：查桥接/旧 SWF/旧包，不要先删题库。`knowledge.learn.error` 有：按真实目录权限/文件系统错误排查。详细 Hook 日志在 `src/hook/dist/hook-log-<端口>.txt`，按端口和账号区分多开窗口。

## 2. 当前宿主已有哪些优化

| 项目 | 当前实现 | 结论 |
|---|---|---|
| 宿主 | Electron 11.5.0 / Chromium 87 | 为保留 PPAPI 被旧内核约束 |
| 插件 | 随包 Clean Flash 34.0.0.376 ia32，来源见 `resources/flash/SOURCE.md` | 本次没有替换 DLL，也没有证明换新版一定更快 |
| 位数 | `flash.js` 检查 Windows PE 架构 | 不能只把 DLL 换为 x64；Electron 和打包架构也必须匹配 |
| 帧率 | 进入游戏默认 30 FPS，菜单可切换 | 已做多开降负载，不需要重复降低默认值 |
| 后台 | 关闭 renderer 后台节流、遮挡降频 | 为挂机计时/行为一致性保留；贸然恢复节流会让功能停顿 |
| 日志 | 主进程缓冲写入、console 限频 | 本次进一步移除等待写库期间的重复日志和残留超时 |

**短期推荐：保留已测运行时，先修兼容层、减少重复工作，再按同一场景测性能。** 不建议直接改为 120/180 FPS、全局关闭 GPU，或盲目更换社区 DLL。这些并非通用提速开关，且高帧率可能改变旧游戏时序。

如仍有卡顿，建议对同一场景各运行 5 分钟，比较 1/3/6 个窗口、30/60 FPS 的 CPU、每进程内存和 `[帧率] 单帧停顿` 日志；可用 Electron `app.getAppMetrics()` 与系统任务管理器联合采样。要区分插件执行、renderer 排版、主进程同步知识文件读写、网络等待。当前知识库每次检索/学习会同步读整个 JSON 文件，记录增多后值得单独量测；本次未测出这一项是当前瓶颈，不据此擅自换数据库。

现有测试验证的是功能正确性，不是性能基准；不承诺具体 CPU/FPS 提升比例。

## 3. 能否升级 Electron 或换 Flash 实现

### 不能直接升级 Electron 后继续加载当前 DLL

Electron 官方 Breaking Changes 明确：**Electron 12 移除了 Pepper Flash 支持**。因此“升级到新版 Electron + 保留当前 PPAPI DLL”不是有效方案。

如果短期继续依赖原生 Flash，更实际的渐进方向是：现代登录/设置壳 + 独立的遗留游戏进程，使用范围受限的本地 IPC 通讯；旧进程只处理游戏，不用于浏览任意网页。它缩小旧内核的暴露面，但不会把遗留进程变成现代安全运行时。当前 `contextIsolation:false` 是为了页面世界里的 SWF expando 桥接，不能不迁移桥接就直接打开隔离开关。

### Ruffle：值得做兼容性原型，不宜立即替换生产

Ruffle 是可嵌入现代网页的 Flash 模拟器。官方说明 AVM2/AS3 已有较好支持，但仍在完善；其兼容进度不等于本游戏通过率。

与本项目直接相关的官方配置：

- `allowScriptAccess` 控制 `ExternalInterface`，默认关闭；只应对可信 SWF 开启。
- Web 版 `socketProxy` 将 Flash Socket 连接转换为 WebSocket 隧道；没有匹配代理时连接失败。不能把浏览器 WASM 当作任意 TCP 客户端。

本项目包含 Socket、`ApplicationDomain.currentDomain`、动态 SWF/`loadBytes`、大量反射和 JS 回调，还依赖网页登录 Cookie。原型必须跑通：登录 → 动态模块加载 → 进战斗/切图 → Socket 往返 → Hook/JS 双向回调 → 答题学习 → 多开与后台运行。仅显示登录页不算成功。对游戏服务器的连接仍需符合服务器许可与客户端协议；本次没有实现网络代理或改游戏协议。

**建议下一阶段先做独立 Ruffle 原型，验证这些关卡，不替换现有默认宿主。** 兼容性通过后才比较速度/内存和迁移成本。

### AIR / 商业维护路线

AIR SDK 文档说明可用 ActionScript 构建 Windows/macOS 等桌面应用。它是应用运行时，**不是能直接交给 Chromium 的 PPAPI 插件**。若有可维护的原始项目与发布授权，可评估 AIR 宿主；当前游戏的网页 Cookie、JS ExternalInterface、资源沙箱与动态模块加载均需重新设计/验证，不能只改一个 DLL 路径。

如必须保留厂商 Flash 行为并需要维护承诺，可向 HARMAN 等正规维护方确认适用产品、平台、分发许可和报价。这是商业咨询方向，不代表已确认本游戏可直接使用某个产品。本次访问 HARMAN 主站/服务页发生 TLS 握手失败，未核实其当前 Flash 商业产品条款，不能承诺价格或可用性。

## 4. 本次验证与边界

- Node 离线回归：新旧协议、畸形输入、超时/迟到结果、HTTP 兜底、缺失/异常 SWF 确认、临时向量库落盘/重开/本地命中/去重/目录写入失败。
- 真实 Electron + 自带 Flash 插件 + SWF11：原生 stringify/parse 均复现1065；纯 AS3 编解码、14组畸形JSON拒绝、控制字符/中文/反斜杠/Unicode 跨桥往返、有界重试状态机、学习→文件→SWF确认通过。
- 生产 `hook.swf` 已重新编译；已有代理测试验证返回字节等于新产物。菜单/主控连接集成测试使用生产 Hook 通过。
- 没有使用用户账号完成真实15题、没有调用付费模型、没有替换插件或重新打发行包。真实活动需在重启客户端加载新 Hook 后验收。

运行（在 `ElectronHost` 目录）：

```powershell
node tools/test-daily-agent-bridge.js
node tools/test-knowledge.js
node tools/test-settings.js
node tools/test-hook.js
node tools/test-swf-cache.js
.\node_modules\electron\dist\electron.exe tools/test-quiz-flash.js
.\node_modules\electron\dist\electron.exe tools/test-daily-automation.js
```

Flash 离线测试需要现有 Flex SDK/Java/PPAPI，可用 `FLEX_SDK`、`PLAYERGLOBAL`、`MYT_TEST_JAVA` 覆盖路径。修改 ActionScript 后须执行 `src/hook/build.ps1`；发布时不要只复制 JS 或只替换 SWF，新旧两端要一起交付。

## 参考资料

- [Electron Breaking Changes：12.0 Removed Pepper Flash support](https://www.electronjs.org/docs/latest/breaking-changes#removed-pepper-flash-support)
- [Ruffle 官方兼容性说明](https://ruffle.rs/compatibility)
- [Ruffle BaseLoadOptions：allowScriptAccess / socketProxy](https://ruffle.rs/js-docs/master/interfaces/Config.BaseLoadOptions.html)
- [AIR SDK 文档与桌面平台介绍](https://airsdk.dev/)
- [HARMAN AIR SDK](https://airsdk.harman.com/)（本次未能访问，商业条款待确认）
