//! Tauri 应用装配 —— 登录窗 + 游戏窗 + 本地代理 + AI 桥。
//!
//! 架构：Rust 主进程（薄壳：窗口/登录/账号/设置/本地代理）+ WebView 内 JS
//! （游戏逻辑、PK AI、菜单条，直接复用 Electron 的 game-preload.js / game-menu.js /
//! game-session-bridge.js / pk-*.js）。Rust 只负责浏览器无关部分，避免重写
//! 数千行 AI 逻辑，同时把 Chromium 内核整个替换掉。

mod accounts;
mod commands;
mod crypto_aes;
mod login;
mod proxy;
mod settings;
mod windows;

use crate::login::LoginService;
use crate::proxy::{AiRouter, ProxyServer};
use crate::settings::SettingsStore;
use serde_json::Value;
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::AtomicU64;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tauri::{Listener, Manager};

/// 主进程共享状态。
pub struct AppState {
    pub login: Arc<LoginService>,
    pub settings: Mutex<SettingsStore>,
    pub proxy_port: Mutex<u16>,
    pub game_windows: Mutex<Vec<String>>,
    pub ai: AiRouter,
    /// web 静态资源目录（开发：rust-host/web；打包：resource_dir()/web）。
    pub web_dir: PathBuf,
    /// 本地代理（登录后注入 cookie；退出时优雅停止）。
    pub proxy: Mutex<Option<ProxyServer>>,
    /// proxy → webview AI 请求的待决回调（id -> oneshot）。
    pub pending_ai: Arc<Mutex<HashMap<String, tokio::sync::oneshot::Sender<(u16, Vec<u8>)>>>>,
    pub ai_seq: Arc<AtomicU64>,
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let login = LoginService::new().expect("login service init");
    let web_dir = default_web_dir();
    let state = Arc::new(AppState {
        login: Arc::new(login),
        settings: Mutex::new(SettingsStore::new()),
        proxy_port: Mutex::new(0),
        game_windows: Mutex::new(Vec::new()),
        ai: AiRouter::default(),
        web_dir,
        proxy: Mutex::new(None),
        pending_ai: Arc::new(Mutex::new(HashMap::new())),
        ai_seq: Arc::new(AtomicU64::new(0)),
    });

    tauri::Builder::default()
        .plugin(tauri_plugin_shell::init())
        .plugin(tauri_plugin_dialog::init())
        .manage(state.clone())
        .setup(move |app| {
            // 开发树 web/；打包后回退 resource_dir()/web（见 default_web_dir）。
            let proxy_port = match tauri::async_runtime::block_on(
                ProxyServer::start(state.web_dir.clone(), state.ai.clone()),
            ) {
                Ok(srv) => {
                    let port = srv.port;
                    // 保活：存到 AppState，退出时优雅停止。
                    *state.proxy.lock().unwrap() = Some(srv);
                    *state.proxy_port.lock().unwrap() = port;
                    port
                }
                Err(e) => {
                    log::error!("swf proxy failed: {e}");
                    0
                }
            };
            log::info!("proxy port = {proxy_port}");

            // 装配 AI 桥：proxy 收到 /www_sjsj/myt/(launcher|pk-ai)/* → eval 到 game webview。
            let pending = state.pending_ai.clone();
            let seq = state.ai_seq.clone();
            let app_handle = app.handle().clone();
            state.ai.set(move |pathname, method, body| {
                let pending = pending.clone();
                let seq = seq.clone();
                let app_handle = app_handle.clone();
                Box::pin(async move {
                    let id = format!("ai-{}", seq.fetch_add(1, std::sync::atomic::Ordering::Relaxed));
                    let (tx, rx) = tokio::sync::oneshot::channel::<(u16, Vec<u8>)>();
                    pending.lock().unwrap().insert(id.clone(), tx);
                    let payload = serde_json::json!({
                        "id": id,
                        "path": pathname,
                        "method": method.as_str(),
                        "body": String::from_utf8_lossy(&body).to_string(),
                    });
                    let script = format!("window.__mytAI && window.__mytAI.dispatchHttp({payload})");
                    // 路由到最近一个 game 窗口（多开时共用 proxy；AI 逻辑全局状态，与 Electron 一致）。
                    let game = app_handle.webview_windows().iter()
                        .find(|(k, _)| k.starts_with("game-")).map(|(_, w)| w.clone());
                    if let Some(w) = game {
                        let _ = w.eval(&script);
                    }
                    match tokio::time::timeout(Duration::from_secs(10), rx).await {
                        Ok(Ok(res)) => res,
                        _ => (503, b"{\"error\":\"AI bridge timeout\"}".to_vec()),
                    }
                })
            });

            // 接收 webview AI 响应事件。
            {
                let pending = state.pending_ai.clone();
                app.listen("myt:ai-response", move |event: tauri::Event| {
                    if let Ok(v) = serde_json::from_str::<Value>(event.payload()) {
                        let id = v.get("id").and_then(|x| x.as_str()).unwrap_or("").to_string();
                        if let Some(tx) = pending.lock().unwrap().remove(&id) {
                            let status = v.get("status").and_then(|x| x.as_u64()).unwrap_or(200) as u16;
                            let body = v.get("body").and_then(|x| x.as_str()).unwrap_or("").as_bytes().to_vec();
                            let _ = tx.send((status, body));
                        }
                    }
                });
            }

            // 账号种子一次性迁移 + 登录窗。
            let seed = state.web_dir.join("assets").join("accounts.json");
            let _ = accounts::migrate_seed(&seed);
            windows::show_login_window(app.handle());

            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            commands::accounts_get,
            commands::accounts_add,
            commands::accounts_update,
            commands::accounts_delete,
            commands::accounts_move,
            commands::login_do,
            commands::login_captcha_refresh,
            commands::windows_count,
            commands::settings_get,
            commands::settings_save,
            commands::settings_runtime,
            commands::flash_status,
            commands::app_quit,
            commands::res_status,
            commands::game_open,
            commands::login_show,
            commands::ai_dispatch,
        ])
        .run(tauri::generate_context!())
        .expect("error while running tauri application");
}

/// 让 State 能访问 Arc<AppState>。
// (State<'_, Arc<AppState>> 直接在命令签名里使用，无需 From impl)

/// 定位 web 资源目录：优先 `<exe_dir>/web`（打包时 tauri 复制 bundle 资源），
/// 其次 `current_dir()/web`（开发树），最后 `resource_dir()/web`。
fn default_web_dir() -> PathBuf {
    let candidates = [
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("web"),
        std::env::current_dir().unwrap_or_default().join("web"),
    ];
    for c in &candidates {
        if c.join("game-wrapper.html").exists() {
            return c.clone();
        }
    }
    // 打包：resource_dir 由 tauri 提供（在 setup 内用 app.path()），这里先兜底。
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("web")
}
