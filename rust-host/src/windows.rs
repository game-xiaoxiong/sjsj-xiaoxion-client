//! 窗口管理 —— 登录窗 + 游戏窗（Tauri / WKWebView）。
//! 与 `ElectronHost/src/game-window.js` 对等，但用系统 WebView + Ruffle 替代
//! Chromium 87 + Flash PPAPI。

use crate::AppState;
use serde_json::Value;
use std::sync::Arc;
use tauri::{Manager, WebviewUrl, WebviewWindowBuilder};

/// 游戏内容区固定 1000x560（SWF 舞台固定尺寸），底部功能菜单条 144。
const CONTENT_W: f64 = 1000.0;
const CONTENT_H: f64 = 560.0;
const MENU_H: f64 = 144.0;

/// 同 game-window.js 的 CHECK_URL —— 4399 校验 ptlogin cookie 后跳进 game.html。
#[allow(dead_code)]
pub const CHECK_URL: &str = "http://ptlogin.4399.com/ptlogin/checkKidLoginUserCookie.do?appId=kid_sjsj&gameUrl=http%3A%2F%2Fsjsj-client.wanwan4399.com%2Fwww_sjsj%2Fgame.html&css=&level=8&loginLevel=8&regLevel=8&onLineStart=false&show=1&isCrossDomain=1&canBack=true&retUrl=http%3A%2F%2Fsjsj-client.wanwan4399.com%2Fwww_sjsj%2Fgame.html";
pub const GAME_URL: &str = "http://sjsj-client.wanwan4399.com/www_sjsj/game.html";

/// 确定性 per-account store id —— 字节级复刻 game-window.js 的双 FNV 哈希，
/// 保证持久化存储按账号隔离。
#[allow(dead_code)]
pub fn account_store_id(username: &str) -> String {
    const M: u64 = u64::MAX;
    const F: u64 = 0x100000001b3;
    let mut h1: u64 = 0xcbf29ce484222325;
    let mut h2: u64 = 0x84222325cbf29ce4;
    for b in username.as_bytes() {
        h1 = (h1 ^ (*b as u64)).wrapping_mul(F);
        h2 = h2.wrapping_mul(F) ^ (*b as u64);
    }
    let mut out = Vec::with_capacity(16);
    for i in 0..8 {
        out.push(((h1 >> (8 * i)) & 0xff) as u8);
    }
    for i in 0..8 {
        out.push(((h2 >> (8 * i)) & 0xff) as u8);
    }
    let hex: String = out.iter().map(|b| format!("{b:02x}")).collect();
    format!(
        "{}-{}-{}-{}-{}",
        &hex[0..8], &hex[8..12], &hex[12..16], &hex[16..20], &hex[20..32]
    )
}

/// 登录窗口（840x560，置顶，多开时可多个）。
pub fn show_login_window(app: &tauri::AppHandle) {
    if let Some(w) = app.get_webview_window("login") {
        let _ = w.show();
        let _ = w.set_focus();
        return;
    }
    let result = WebviewWindowBuilder::new(app, "login", WebviewUrl::App("login/index.html".into()))
        .title("小熊酱 - 登录")
        .inner_size(840.0, 560.0)
        .resizable(false)
        .always_on_top(true)
        // 注入 window.api（等价 Electron preload-login.js），先于 login.js 执行
        .initialization_script(include_str!("../web/api-bridge.js"))
        .build();
    if let Err(e) = result {
        log::error!("login window build failed: {e}");
    }
}

/// 游戏窗口。`cookies` 为登录返回的 cookie map（写入 SW 供请求携带）。
pub async fn open_game_window(
    app: &tauri::AppHandle,
    state: &Arc<AppState>,
    username: &str,
    cookies: Value,
) -> Result<(), String> {
    let port = *state.proxy_port.lock().unwrap();
    let wid = format!("game-{}", username);

    // 组装 wrapper URL：把 gameUrl / proxyPort / uid 交给 game-wrapper.html，
    // 由它注册 Service Worker 拦截游戏源请求 → 本地代理，并用 Ruffle 播放 SWF。
    let game_url = GAME_URL.to_string();
    let proxy_port = port;
    let uid = username.to_string();
    let wrapper = format!(
        "game-wrapper.html?url={}&proxyPort={}&uid={}",
        urlencode(&game_url),
        proxy_port,
        urlencode(&uid)
    );

    let result = WebviewWindowBuilder::new(app, &wid, WebviewUrl::App(wrapper.into()))
        .title(format!("小熊酱 [{username}]"))
        .inner_size(CONTENT_W, CONTENT_H + MENU_H + 20.0)
        .resizable(false)
        .build();

    match result {
        Ok(w) => {
            // 把登录 cookie + 设置交给 webview：通过注入脚本写 __mytSession/__mytSettings。
            let cookie_json = serde_json::to_string(&cookies).unwrap_or_else(|_| "{}".into());
            let settings_json = state.settings.lock().unwrap().get_public().to_string();
            let init = format!(
                "window.__mytSession = {{ port: {proxy_port}, uid: {uid:?}, cookies: {cookie_json} }};\
                 window.__mytSettings = {settings_json};"
            );
            let _ = w.eval(&init);
            state.game_windows.lock().unwrap().push(wid.clone());
            Ok(())
        }
        Err(e) => Err(format!("game window build failed: {e}")),
    }
}

// 注意：CHECK_URL / account_store_id 为兼容 Electron 版语义保留（多开分桶后续用）。
// web_dir 已由 AppState.web_dir 提供，不再单列。

fn urlencode(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => out.push(b as char),
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}
