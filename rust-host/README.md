# 小熊酱登录器（Rust / macOS 版）

4399《神将世界》登录启动器的 **macOS 原生版**，用 **Rust + Tauri 2** 重写。
对比 Windows 版（Electron 11 / Chromium 87 / Flash PPAPI）的核心变化：

| 维度 | Windows 版（Electron） | 本版（Rust + Tauri） |
|---|---|---|
| 内核 | Chromium 87（~200MB 随包） | 系统 WKWebView（macOS 自带，0MB） |
| Flash | Adobe PPAPI 插件 `pepflashplayer.dll`（8.9MB，仅 ia32） | **Ruffle**（Rust Flash 模拟器，跨平台） |
| 语言 | JS/Node（主进程） | **Rust**（主进程：窗口/登录/账号/代理） |
| 包体积 | ~250MB（zip） | **实测 Rust 二进制 4.8MB**；含 Ruffle 整包 ~40~50MB |
| 平台 | 仅 Windows（ia32） | **macOS（arm64 / x64）**，可扩展 Windows/Linux |

## 架构

```
Rust 主进程（薄壳）                          WKWebView（Tauri）
┌─────────────────────────────┐            ┌──────────────────────────┐
│ main.rs / lib.rs            │            │ login/index.html         │
│  ├─ login.rs   4399 ptlogin │──HTTP──┐   │   └─ login.js（原样复用） │
│  │   + crypto_aes AES-CBC   │        │   │      └─ api-bridge.js    │
│  ├─ accounts.rs 账号 JSON   │        │   │                          │
│  ├─ settings.rs 设置        │        │   │ game-wrapper.html        │
│  ├─ windows.rs 窗口管理     │        │   │  └─ iframe → 本地代理     │
│  └─ proxy.rs 本地资源代理   │◄──同源─┘   │      └─ game.html（改写）  │
│      ├─ 透传/重试/并发闸门  │            │          ├─ Ruffle 播放SWF│
│      ├─ hook.swf 注入       │            │          ├─ preload-inject│
│      ├─ SWF 缓存/合并       │            │          ├─ game-preload  │
│      └─ 跨源 CORS 放行      │            │          └─ ai-bridge     │
└─────────────────────────────┘            └──────────────────────────┘
```

**关键设计**：PK AI、答题器、副本智能、菜单条等**游戏内逻辑全部保留在 webview
里以 JS 运行**（`game-preload.js` / `game-menu.js` / `game-session-bridge.js` /
`pk-*.js` 原样复用），Rust 只负责浏览器无关的部分。这样：
- 不必把数千行 AI 逻辑翻译成 Rust（省时间、少出错、行为一致）；
- AI 请求在页面内本地处理（`electron-shim.js` 把 `ipcRenderer` 桥到页面 AI 逻辑），
  反而比 Electron 的跨进程 IPC 更快；
- 用 `electron-shim.js` 提供 `require/process/ipcRenderer` 最小桩，让这些
  CommonJS 模块在无 Node 的 WKWebView 里直接跑。

## 为什么游戏窗走「本地逆代理」而不是 `session.setProxy`

Electron 能用 `session.setProxy()`（浏览器级透明代理）。macOS 的 WKWebView/
Tauri 没有等价 API。所以游戏窗改为经 `http://127.0.0.1:<proxyPort>/www_sjsj/game.html`
**同源加载**：代理把 game.html 回源后改写（主 SWF embed → 本地 hook.swf、注入
Ruffle + preload），所有后续资源请求都打到代理（透传/缓存/改写），并放宽 CORS
（`Access-Control-Allow-Origin: *`）。因整体同源，页面可自由注入脚本、访问 iframe。

登录 cookie 由 Rust 端 `game_open` 注入代理（`ProxyServer::set_cookies`），转发到
游戏源时自动带上 `Cookie` 头。

## 构建

```bash
cd rust-host
# 先放好 Ruffle（见 web/ruffle/README.md）
cargo tauri build        # 产出 .app / .dmg（macOS）
# 或仅编译检查
cargo check
```

开发运行：

```bash
cargo tauri dev
```

## 目录

```
rust-host/
├── Cargo.toml            # Tauri 2 + reqwest + aes/cbc/md5 + tokio
├── tauri.conf.json       # frontendDist=web，withGlobalTauri
├── src/
│   ├── main.rs / lib.rs  # 入口 + 装配（proxy、AI 桥、事件）
│   ├── crypto_aes.rs     # OpenSSL Salted__ AES-256-CBC（4399 密码）
│   ├── login.rs          # 4399 ptlogin 两步登录 + 验证码
│   ├── accounts.rs       # 账号 JSON（AppSupport）
│   ├── settings.rs       # 设置 JSON（AppSupport）
│   ├── windows.rs        # 登录窗/游戏窗（Tauri WKWebView）
│   ├── commands.rs       # IPC 命令（等价 ipcMain.handle）
│   └── proxy/            # 本地资源代理（透传/hook/缓存/CORS/AI 桥）
│       ├── proxy.rs
│       ├── cache.rs      # SWF 内存缓存 + LRU
│       └── rewrite.rs    # game.html embed 改写
└── web/
    ├── login/            # 登录 UI（自 ElectronHost/renderer/login 复制）
    ├── game-wrapper.html # 游戏窗壳（iframe + 底部菜单条）
    ├── electron-shim.js  # require/process/ipcRenderer 桩
    ├── ai-bridge.js      # webview 内 AI 宿主（IPC + HTTP 双通道）
    ├── preload-inject.js # 注入 game.html：模块加载 + Ruffle + 引导
    ├── api-bridge.js     # window.api（Tauri invoke 桥）
    ├── game-preload.js   # PK 观察/命令（复用 Electron 版）
    ├── game-menu.js      # 底部菜单条逻辑（复用）
    ├── game-session-bridge.js / pk-*.js  # AI 逻辑（复用）
    └── assets/           # hook.swf / pathfind.json / game-data.json
```

## 与 Electron 版的功能对照

| 功能 | Electron 版 | Rust 版 |
|---|---|---|
| 4399 ptlogin + AES | `login-service.js` | `login.rs`（逐字节等价） |
| 账号 CRUD/排序 | `accounts.js` | `accounts.rs` |
| 设置（模型/向量库） | `settings-store.js` | `settings.rs` |
| 本地资源代理 | `swf-proxy.js` | `proxy.rs` |
| 登录窗/游戏窗 | `main.js` + `game-window.js` | `windows.rs` |
| PK AI / 答题器 / 副本智能 | 主进程 JS | webview JS（原样复用，本地 IPC） |
| Flash 播放 | Chromium + PPAPI | Ruffle（WASM） |
| 探针/日志 | `logger.js` | `log` crate（`~/Library/Logs/`） |

## 移植注意

- **登录加密**：`crypto_aes.rs` 与 `crypto-aes.js` 逐字节等价（EVP_BytesToKey+MD5、
  AES-256-CBC、`Salted__` 前缀）。改动加密会导致 4399 解不出密码。
- **账号/设置路径**：`~/Library/Application Support/小熊酱登录器/`（与 Windows
  `%APPDATA%` 同构，字段名一致，可跨平台互拷）。
- **多开 cookie**：当前代理共享一个 cookie 集（与 Electron 每 session 分 cookie
  不同）。多账号同时在线需按窗口隔离（见「后续优化」）。
- **Ruffle 兼容性**：见 `web/ruffle/README.md`；个别 AVM2 特性可能需在
  `game-preload.js` 里兜底。

## 后续优化（见仓库根 `RUST_MAC_PORT.md`）

1. 多开 cookie 按 `persist:acc_<storeId>` 隔离（代理内分桶）。
2. 用 `keyring` crate 把 API Key 存 macOS Keychain（替换 0600 文件）。
3. 探针日志改 `tracing` + 滚动文件。
4. Windows/Linux 打包：`cargo tauri build --target x86_64-pc-windows-msvc` /
   `--target x86_64-unknown-linux-gnu`（Ruffle 与 Tauri 均跨平台）。
