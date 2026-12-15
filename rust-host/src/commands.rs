//! Tauri IPC 命令 —— 与 `ElectronHost/src/main.js` 的 ipcMain.handle 对应。
//! 前端 `web/api-bridge.js` 把 `window.api.*` 桥接到这些命令。

use crate::accounts::{self, Account};
use crate::AppState;
use serde_json::{json, Value};
use std::sync::Arc;
use tauri::State;

/// `accounts:get`
#[tauri::command]
pub fn accounts_get() -> Vec<Account> {
    accounts::load()
}

/// `accounts:add` —— 有同名则更新，否则追加。
#[tauri::command]
pub fn accounts_add(acc: Option<Value>) -> Vec<Account> {
    let mut list = accounts::load();
    let username = acc.as_ref().and_then(|a| a.get("username")).and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
    let password = acc.as_ref().and_then(|a| a.get("password")).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let note = acc.as_ref().and_then(|a| a.get("note")).and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
    if let Some(found) = list.iter_mut().find(|a| a.username == username) {
        found.password = password;
        found.note = note;
    } else {
        list.push(Account { username, password, note });
    }
    let _ = accounts::save(&list);
    list
}

/// `accounts:update` —— 按 index 替换（保持顺序）。
#[tauri::command]
pub fn accounts_update(args: Option<Value>) -> Vec<Account> {
    let mut list = accounts::load();
    let index = args.as_ref().and_then(|a| a.get("index")).and_then(|v| v.as_i64()).unwrap_or(-1);
    if index >= 0 && (index as usize) < list.len() {
        list[index as usize] = Account {
            username: args.as_ref().and_then(|a| a.get("username")).and_then(|v| v.as_str()).unwrap_or("").trim().to_string(),
            password: args.as_ref().and_then(|a| a.get("password")).and_then(|v| v.as_str()).unwrap_or("").to_string(),
            note: args.as_ref().and_then(|a| a.get("note")).and_then(|v| v.as_str()).unwrap_or("").trim().to_string(),
        };
        let _ = accounts::save(&list);
    }
    list
}

/// `accounts:delete`
#[tauri::command]
pub fn accounts_delete(index: i64) -> Vec<Account> {
    let mut list = accounts::load();
    if index >= 0 && (index as usize) < list.len() {
        list.remove(index as usize);
        let _ = accounts::save(&list);
    }
    list
}

/// `accounts:move` —— 上下移动排序（delta = -1 / +1）。
#[tauri::command]
pub fn accounts_move(args: Option<Value>) -> Vec<Account> {
    let mut list = accounts::load();
    let index = args.as_ref().and_then(|a| a.get("index")).and_then(|v| v.as_i64()).unwrap_or(-1);
    let delta = args.as_ref().and_then(|a| a.get("delta")).and_then(|v| v.as_i64()).unwrap_or(0);
    let len = list.len() as i64;
    if delta != 0 && index >= 0 && index < len && index + delta >= 0 && index + delta < len {
        let item = list.remove(index as usize);
        list.insert((index + delta) as usize, item);
        let _ = accounts::save(&list);
    }
    list
}

/// `login:do` —— 4399 ptlogin 登录。
#[tauri::command]
pub async fn login_do(
    state: State<'_, Arc<AppState>>,
    args: Option<Value>,
) -> Result<Value, String> {
    let username = args.as_ref().and_then(|a| a.get("username")).and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
    let password = args.as_ref().and_then(|a| a.get("password")).and_then(|v| v.as_str()).unwrap_or("").to_string();
    if username.is_empty() || password.is_empty() {
        return Ok(json!({ "ok": false, "error": "账号或密码不能为空", "count": 0, "flash": false }));
    }
    // captcha: { sessionId, code }
    let captcha = args.as_ref().and_then(|a| a.get("captcha")).and_then(|v| v.as_object()).map(|c| {
        let sid = c.get("sessionId").and_then(|v| v.as_str()).unwrap_or("").to_string();
        let code = c.get("code").and_then(|v| v.as_str()).unwrap_or("").to_string();
        (sid, code)
    });

    let login = state.login.clone();
    let result = match captcha {
        Some((sid, code)) => login.invoke(&username, &password, Some((&sid, &code))).await,
        None => login.invoke(&username, &password, None).await,
    };

    let count = state.game_windows.lock().map(|w| w.len()).unwrap_or(0);
    Ok(json!({
        "ok": result.ok,
        "error": result.error,
        "count": count,
        "flash": true, // macOS：无 PPAPI 插件，Flash 由 Ruffle（WASM）提供
        "needCaptcha": result.need_captcha,
        "captchaId": result.captcha_id,
        "image": result.image,
    }))
}

/// `login:captcha-refresh`
#[tauri::command]
pub async fn login_captcha_refresh(
    state: State<'_, Arc<AppState>>,
    captcha_id: String,
) -> Result<Value, String> {
    let login = state.login.clone();
    match login.refresh_captcha(&captcha_id).await {
        Ok(image) => Ok(json!({ "ok": true, "image": image })),
        Err(e) => Ok(json!({ "ok": false, "error": format!("换一张失败：{e}") })),
    }
}

/// `windows:count`
#[tauri::command]
pub fn windows_count(state: State<'_, Arc<AppState>>) -> usize {
    state.game_windows.lock().map(|w| w.len()).unwrap_or(0)
}

/// `settings:get`
#[tauri::command]
pub fn settings_get(state: State<'_, Arc<AppState>>) -> Value {
    state.settings.lock().unwrap().get_public()
}

/// `settings:save`
#[tauri::command]
pub fn settings_save(state: State<'_, Arc<AppState>>, value: Value) -> Value {
    state.settings.lock().unwrap().save(value)
}

/// `settings:runtime`
#[tauri::command]
pub fn settings_runtime(state: State<'_, Arc<AppState>>) -> Value {
    let port = *state.proxy_port.lock().unwrap();
    json!({
        "port": port,
        "host": "127.0.0.1",
        "localOnly": true,
        "gameWindows": state.game_windows.lock().map(|w| w.len()).unwrap_or(0),
        "route": "/www_sjsj/myt/launcher/session",
    })
}

/// `flash:status` —— macOS 无 PPAPI 插件。
#[tauri::command]
pub fn flash_status() -> Value {
    json!({ "path": Value::Null, "candidates": [] })
}

/// `app:quit`
#[tauri::command]
pub fn app_quit(app: tauri::AppHandle) {
    app.exit(0);
}

/// `res:status` —— 本地 SWF 仓库状态（Rust 版简化：随包静态）。
#[tauri::command]
pub fn res_status(state: State<'_, Arc<AppState>>) -> Value {
    let port = *state.proxy_port.lock().unwrap();
    json!({ "ready": port > 0, "proxyPort": port, "proxyEnabled": port > 0, "items": [] })
}

/// 打开游戏窗口（登录成功后被前端调用；等价 main.js manager.open）。
#[tauri::command]
pub async fn game_open(
    app: tauri::AppHandle,
    state: State<'_, Arc<AppState>>,
    username: String,
    cookies: Value,
) -> Result<Value, String> {
    // 把登录 cookie 注入本地代理（逆代理转发时携带，游戏源才能识别会话）。
    if let Some(proxy) = state.proxy.lock().unwrap().as_ref() {
        let mut map = std::collections::HashMap::new();
        if let Some(obj) = cookies.as_object() {
            for (k, v) in obj {
                if let Some(s) = v.as_str() {
                    map.insert(k.clone(), s.to_string());
                }
            }
        }
        proxy.set_cookies(map);
    }
    crate::windows::open_game_window(&app, &state, &username, cookies).await?;
    Ok(json!({ "ok": true }))
}

/// 打开登录窗口（多开）。
#[tauri::command]
pub fn login_show(app: tauri::AppHandle) {
    crate::windows::show_login_window(&app);
}

/// AI 桥：把 webview 内 JS 的请求（game-agent-request 等）经由 Tauri 命令转发。
/// 前端 `ai-bridge.js` 用 `window.__TAURI__.core.invoke('ai:dispatch', req)` 调用。
#[tauri::command]
pub fn ai_dispatch(state: State<'_, Arc<AppState>>, request: Value) -> Value {
    let _ = (&state.ai, &request);
    // 深链 AI（知识检索 / PK 决策 / 会话）在 webview 内 `ai-bridge.js` 处理；
    // 这里仅作占位返回，避免主进程重实现数千行 AI 逻辑。
    json!({ "ok": false, "error": "AI dispatch handled in webview" })
}
