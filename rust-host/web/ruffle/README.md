# Ruffle（Flash 播放器）

Rust 版用 **Ruffle**（Rust 写成的 Flash Player 模拟器，编译为 WASM）替代
Adobe Flash PPAPI 插件。这样既不需要 Chromium 内核，也不需要 Windows 专属的
`pepflashplayer.dll`，天然跨平台（macOS / Windows / Linux）。

## 获取 ruffle.js + .wasm

Ruffle 以 npm / GitHub Releases 分发。推荐固定一个版本（如 0.1.x nightly）：

```bash
# 方式 A：npm
npm pack ruffle-core   # 或用 pnpm/yarn
# 解开后把 dist/ 里的 ruffle.js、ruffle.wasm 复制到本目录

# 方式 B：直接从 GitHub Releases
# https://github.com/ruffle-rs/ruffle/releases
# 下载 ruffle-0.1.0-nightly-XXXX-web-selfhosted.zip
```

本目录需要两个文件：

```
ruffle/
├── ruffle.js     # polyfill + player（自动接管 <object>/<embed>/<param> 里的 SWF）
└── ruffle.wasm   # Flash 虚拟机（AVM1/AVM2、渲染、音频、网络、socket）
```

`preload-inject.js` 会先 `load('/assets/ruffle/ruffle.js')`（由代理注入到改写后的
game.html），然后 `window.RufflePlayer.newest().polyfill()` 接管页内 SWF 标签。
SWF 的加载、渲染（GPU/Canvas）、脚本、网络（XMLSocket 到游戏服务器）都由 Ruffle
在 WKWebView 里完成，**不需要任何浏览器插件**。

## 已知取舍（相对真实 Flash 插件）

- Ruffle 对 AVM2（AS3）的支持在较新版本已接近完整，但个别 4399 专属 API
  （如部分 `ExternalInterface` 桥、`LocalConnection`）可能不完全兼容；
  本仓库的 hook 注入与 PK 观察走 `ExternalInterface`，若 Ruffle 有缺口，
  可在 `game-preload.js` 里把观察改为「页面轮询 + 协议抓包」兜底。
- Ruffle 的 socket（XMLSocket/Socket）在 WASM 里模拟，性能与真实插件接近，
  但 `crossdomain.xml` 策略由 Ruffle 自身处理（代理已宽松放行）。
- 若某处 SWF 无法在 Ruffle 下运行，回退方案是 macOS 原生 `WKWebView` 也无法
  跑 Flash（Flash 已停止支持），所以 Ruffle 是 macOS 唯一可行路线。
