# macOS Rust 移植 + 底层优化 + 打包瘦身 分析

> 结论：用 **Rust + Tauri 2 + Ruffle** 把 Windows Electron 版移植到 macOS，可同时
> 解决「Mac 支持」「内核优化」「包体积过大」三个问题。落地代码见 `rust-host/`。

---

## 1. 为什么现在只能在 Windows 跑，且包这么大

当前实现是 **Electron 11（Chromium 87）+ Adobe Flash PPAPI 插件**：

| 项 | 说明 | 体积 |
|---|---|---|
| Electron 11 | 自带 Chromium 87 + Node（整个浏览器内核随包分发） | ~200MB |
| `pepflashplayer.dll` | Flash PPAPI 插件（ia32，`resources/flash/`） | 8.9MB |
| hook.swf / JS 源码 / asar | 业务代码 | ~5MB |
| **合计** | | **~250MB** |

关键约束：
- **Flash 插件只剩 Windows 32 位版**（Adobe 2020 年停更），`arch=ia32` 写死；
- **Chromium 87 是最后一个原生支持 Flash PPAPI 的 Chromium**，Electron 11 被钉死；
- macOS 的 `WKWebView` 不支持 Flash PPAPI → Windows 版无法直接跑 Mac；
- Chromium 内核随包分发 → 体积无法压缩到原生水平。

## 2. 方案：Rust + Tauri + Ruffle

三个决定：

### ① 用 Tauri（Rust）替换 Electron —— 去掉 Chromium 内核
- macOS 用**系统自带 WKWebView**（Tauri 的 webview），**不打包任何浏览器内核**。
- 主进程用 Rust：窗口、4399 登录（HTTP+AES）、账号/设置、本地资源代理。
- 二进制 `opt-level="z"` + `lto` + `strip`，约 **10~15MB**。

### ② 用 Ruffle 替换 Flash PPAPI —— 去掉 Flash 插件 + 支持 Mac
- **Ruffle** 是 Rust 写的 Flash Player 模拟器（编译为 WASM），跨平台、无需系统插件。
- 在 WKWebView 里 `ruffle.polyfill()` 自动接管 SWF，AVM1/AVM2、渲染、音频、
  socket 都在 WASM 里跑。
- 不再依赖 `pepflashplayer.dll`，也不再被 `ia32` 绑死。

### ③ 保留游戏内 AI 逻辑在 webview（JS）—— 不重写数千行 AI
- `game-preload.js` / `game-menu.js` / `game-session-bridge.js` / `pk-*.js`
  原样复用（它们是页面脚本，本就要在页面跑）。
- `electron-shim.js` 提供 `require/process/ipcRenderer` 最小桩，让这些 CommonJS
  模块在无 Node 的 WKWebView 里运行。
- AI 请求在**页面内本地处理**（免主进程 IPC 往返），比 Electron 更快。

## 3. 包体积对比

| 方案 | 内核 | Flash | 业务 | 体积 |
|---|---|---|---|---|
| Electron 11 + Flash（现状） | Chromium 87 ~200MB | 8.9MB | 5MB | **~250MB** |
| Swift + WKWebView + Ruffle（旧 mac-master） | 0（系统） | Ruffle ~30MB | 5MB | ~40MB |
| **Rust + Tauri + Ruffle（本方案）** | 0（系统） | Ruffle ~30MB | 3MB + Rust 4.8MB | **~40~50MB** |

> 实测：`cargo build --release` 的 `maiyatang-rust` 二进制 **4.8MB**
> （`opt-level="z"` + `lto` + `strip`），比 Electron 核心（~200MB）小 40 倍；
> 加 Ruffle wasm（~30MB）+ web 资源（~4MB），整包约 **40~50MB**，约省 80%+。

**再瘦身手段（若需要 <30MB）**：
- Ruffle 只打包 `avm1` 特性（游戏是 AS2/AVM1 → 可省掉 AVM2，减 ~15MB）；
- `brotli` 压缩 Ruffle wasm，运行期解压（`compress` 插件）；
- `strip = true` + `opt-level="z"` + `lto` + `codegen-units=1`（Cargo.toml 已配）；
- 只保留 mac arm64 单架构（`--target aarch64-apple-darwin`）。

## 4. 游戏底层还能怎么优化

现状（Electron 版已做）：源站并发闸门 8、keep-alive 复用、SWF 内存缓存+请求合并、
hook-log 批量异步写、跨域直连豁免、失败上报不重试占闸门。

**Rust 版再进一步**（`proxy.rs` 已实现）：

| 优化 | 说明 | 收益 |
|---|---|---|
| **连接池** | `reqwest::Client` `pool_max_idle_per_host=8` | 多开高并发免每请求握手/慢启动 |
| **并发闸门** | 全局 `Semaphore(8)`，超出排队 | 登录高峰不打满源站（全员超时） |
| **SWF 缓存 + 合并** | LRU 200 条 / 64MB，多开只回源一次 | 省带宽、省源站压力 |
| **连接级致命错误快速失败** | `is_connect()` 直接 break，不重试 | 不再白占闸门 30s |
| **hook-log 批量异步写** | tokio append，不阻塞转发 | 高频 POST 不再拖慢代理 |
| **跨源 CORS 放行** | 逆代理模式加 `Access-Control-Allow-Origin: *` | 同源加载下游戏内 XHR 正常 |
| **AI 本地 IPC** | webview 内直接 `dispatchKnowledge`（免主进程） | 去掉 IPC 序列化往返 |

**游戏内层（webview / Ruffle）还能优化**：
- **观测压缩**：`pkObservation()` 每次 ~1.4KB JSON，可改紧凑 schema / delta 帧
  （`pk-agent-optimization-plan.md` §2 已列目标 <400B）；
- **指挥频率自适应**：L3 指挥现在固定 2Hz，改为按模型实际延迟调整，每局模型调用
  可降 30~50%（文档 §2 目标）；
- **Ruffle 渲染**：`ruffle.wasm` 用 GPU/Canvas 渲染，比旧插件在现代 Mac 上开销更低，
  且 `backgroundThrottling` 无需 Electron 那种 hack（WKWebView 默认处理遮挡）。

## 5. 风险与回退

- **Ruffle 兼容性**：AS3/AVM2 个别 4399 专属 API（`ExternalInterface`、
  `LocalConnection`）可能不完全兼容；兜底：`game-preload.js` 把 PK 观察改为
  「页面轮询 + 协议抓包」。若 SWF 完全跑不动，macOS 无 Flash 可替代，
  Ruffle 是唯一可行路线。
- **多开 cookie**：当前代理共享单 cookie 集；需按 `persist:acc_<storeId>` 分桶。
- **逆代理 vs 透明代理**：WKWebView 无 `setProxy`，改同源逆代理，跨域 XHR 靠
  CORS 放宽；若某跨域接口不带 CORS 且被游戏 XHR 调用，需在 `electron-shim.js`
  里把该请求 patch 成绝对地址走代理。

## 6. 目录

- 代码：`rust-host/`（Tauri 2 Rust 工程 + `web/` 前端资源）
- Ruffle 获取：`rust-host/web/ruffle/README.md`
- 构建：`cd rust-host && cargo tauri build`
