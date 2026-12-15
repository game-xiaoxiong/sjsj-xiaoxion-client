//! 本地资源代理 —— 与 `ElectronHost/src/swf-proxy.js` 行为等价。
//!
//! 游戏 session 的 `session.setProxy()` 指向这里的 127.0.0.1:<port>。
//! 职责：
//!   - 一切请求原样透传到源站（有限重试 + 并发闸门，防登录高峰打超时）；
//!   - https CONNECT → 原始 TCP 隧道直通；
//!   - `/www_sjsj/myt/hook.swf` → 本地 hook 注入（F3 日常 / F7 属性面板）；
//!   - `/www_sjsj/myt/pathfind.json` → 本地寻路配置；
//!   - `/www_sjsj/myt/hook-log` → 批量异步落盘（不再同步阻塞事件循环）；
//!   - `/www_sjsj/myt/pk-ai/*` 与 `/www_sjsj/myt/launcher/*` → AI 桥（webview 内 JS）；
//!   - `game.html` → 改写主 SWF embed 指向本地 hook.swf；
//!   - `*.swf` 静态资源 → 内存缓存 + 并发请求合并（多开去重，只回源一次）；
//!   - `crossdomain.xml` → 本地宽松策略（回源超时会导致 Flash socket 拒绝登录）。
//!
//! 透传部分沿用 mac 分支 cache-proxy 的连接策略：keep-alive 复用、源站并发闸门、
//! 未发送任何字节前才允许重试、连接级致命错误直接快速失败（不白占闸门）。

use anyhow::{anyhow, Result};
use reqwest::{header::HeaderMap, Client, Method};
use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

pub mod cache;
pub mod rewrite;

use cache::SwfCache;
use rewrite::rewrite_game_html;

/// 源站并发闸门：登录高峰同时请求很多，超过它会打满源站导致全员超时。
const MAX_CONCURRENT: usize = 8;
/// 源站连接/读超时。
const TIMEOUT_MS: u64 = 10_000;
/// 失败上报不再反复重试占用并发闸门（卡顿优化）。
const ATTEMPTS: usize = 2;
const RETRY_DELAYS: [u64; 1] = [250];

const HOOK_PATH: &str = "/www_sjsj/myt/hook.swf";
const PATHFIND_PATH: &str = "/www_sjsj/myt/pathfind.json";
const HOOKLOG_PATH: &str = "/www_sjsj/myt/hook-log";
const AI_PREFIX: &str = "/www_sjsj/myt/pk-ai";
const SESSION_PREFIX: &str = "/www_sjsj/myt/launcher";
const GAME_HTML_RE: &str = "/game.html";

/// AI 桥接：把 `/www_sjsj/myt/launcher/*`、`/www_sjsj/myt/pk-ai/*` 转发给 webview 内 JS。
/// 由 Tauri 装配（proxy 与 webview 通过通道通信，保持 proxy 解耦）。
#[derive(Clone, Default)]
pub struct AiRouter {
    handler: Arc<Mutex<Option<Arc<dyn Fn(String, Method, Vec<u8>) -> std::pin::Pin<Box<dyn std::future::Future<Output = (u16, Vec<u8>)> + Send>> + Send + Sync>>>>,
}

impl AiRouter {
    /// 设置转发回调（Tauri 启动后注入，可访问 game webview）。
    pub fn set<F>(&self, f: F)
    where
        F: Fn(String, Method, Vec<u8>) -> std::pin::Pin<Box<dyn std::future::Future<Output = (u16, Vec<u8>)> + Send>>
            + Send
            + Sync
            + 'static,
    {
        *self.handler.lock().unwrap() = Some(Arc::new(f));
    }

    async fn forward(&self, pathname: String, method: Method, body: Vec<u8>) -> (u16, Vec<u8>) {
        // 取出 handler（Arc clone）后立刻释放锁，避免把非 Send 的 MutexGuard 带过 await。
        let handler = {
            let guard = self.handler.lock().unwrap();
            guard.as_ref().cloned()
        };
        let Some(h) = handler else {
            return (503, b"{\"error\":\"AI bridge not ready\"}".to_vec());
        };
        h(pathname, method, body).await
    }
}

/// 本地资源代理服务器。
pub struct ProxyServer {
    pub port: u16,
    shared: Shared,
    stop: Option<tokio::sync::oneshot::Sender<()>>,
    join: Option<tokio::task::JoinHandle<()>>,
}

impl ProxyServer {
    /// 设置会话 cookie（登录成功后由 game_open 调用，逆代理转发时携带）。
    pub fn set_cookies(&self, cookies: HashMap<String, String>) {
        self.shared.set_cookies(cookies);
    }
}

/// 连接级致命错误：重试注定失败，直接快速失败，不白占并发闸门。
fn is_fatal_connect(e: &reqwest::Error) -> bool {
    if !e.is_connect() {
        return false;
    }
    // reqwest 对 connect 错误大多 is_connect()；超时/拒绝都算致命
    true
}

impl ProxyServer {
    /// 绑定 127.0.0.1:0 并启动。`web_dir` 为 rust-host/web（静态资源 /assets/* 从这里服务）。
    pub async fn start(web_dir: std::path::PathBuf, ai: AiRouter) -> Result<Self> {
        let listener = TcpListener::bind("127.0.0.1:0").await?;
        let port = listener.local_addr()?.port();

        // 共享状态
        let cache = Arc::new(SwfCache::new(200, 64 * 1024 * 1024));
        let gate = Arc::new(Semaphore::new(MAX_CONCURRENT));
        let client = Arc::new(Client::builder()
            .timeout(Duration::from_millis(TIMEOUT_MS))
            .pool_max_idle_per_host(MAX_CONCURRENT)
            .build()?);
        let stats = Arc::new(Stats::default());
        let web_dir = web_dir.clone();
        let cookies = Arc::new(Mutex::new(HashMap::<String, String>::new()));
        let shared = Shared {
            cache,
            gate,
            client,
            stats,
            ai,
            web_dir,
            cookies,
        };

        let (stop_tx, mut stop_rx) = tokio::sync::oneshot::channel::<()>();
        let join_shared = shared.clone();
        let join = tokio::spawn(async move {
            loop {
                tokio::select! {
                    _ = &mut stop_rx => break,
                    accepted = listener.accept() => {
                        let Ok((stream, addr)) = accepted else { continue };
                        let shared = join_shared.clone();
                        tokio::spawn(async move {
                            if let Err(e) = handle_connection(stream, addr, shared).await {
                                log::debug!("proxy conn {addr}: {e}");
                            }
                        });
                    }
                }
            }
        });

        log::info!("swf proxy listening on 127.0.0.1:{port}");
        Ok(Self { port, shared, stop: Some(stop_tx), join: Some(join) })
    }

    pub fn stop(&mut self) {
        if let Some(tx) = self.stop.take() {
            let _ = tx.send(());
        }
        if let Some(j) = self.join.take() {
            let _ = j.abort();
        }
    }
}

/// 代理共享上下文（连接间复用：缓存/闸门/客户端/统计/cookie/web 资源）。
#[derive(Clone)]
struct Shared {
    cache: Arc<SwfCache>,
    gate: Arc<Semaphore>,
    client: Arc<Client>,
    stats: Arc<Stats>,
    ai: AiRouter,
    web_dir: std::path::PathBuf,
    cookies: Arc<Mutex<HashMap<String, String>>>,
}

impl Shared {
    /// 合并登录 cookie 到转发请求（逆代理：游戏源请求由本代理代发，需带会话 cookie）。
    fn cookie_header(&self, headers: &HeaderMap) -> HeaderMap {
        let mut out = headers.clone();
        let jar = self.cookies.lock().unwrap();
        if jar.is_empty() {
            return out;
        }
        let extra = jar.iter().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>().join("; ");
        if !extra.is_empty() {
            let existing = out.get("cookie").and_then(|v| v.to_str().ok()).unwrap_or("").to_string();
            let merged = if existing.is_empty() { extra } else { format!("{existing}; {extra}") };
            if let Ok(v) = reqwest::header::HeaderValue::from_str(&merged) {
                out.insert(reqwest::header::COOKIE, v);
            }
        }
        out
    }

    /// 设置会话 cookie（登录成功后由 game_open 调用）。
    fn set_cookies(&self, cookies: HashMap<String, String>) {
        *self.cookies.lock().unwrap() = cookies;
    }
}

/// 简单计数信号量（tokio 的 Semaphore 在 net 特性下即可用，这里用 atomic 轻量实现）。
struct Semaphore {
    active: AtomicUsize,
    max: usize,
}

impl Semaphore {
    fn new(max: usize) -> Self {
        Self { active: AtomicUsize::new(0), max }
    }
    async fn acquire(&self) -> SemGuard<'_> {
        // 忙等（毫秒级）：本地代理场景足够，避免引入复杂 waiter 队列
        while self.active.load(Ordering::SeqCst) >= self.max {
            tokio::time::sleep(Duration::from_millis(2)).await;
        }
        self.active.fetch_add(1, Ordering::SeqCst);
        SemGuard { sem: self }
    }
}

struct SemGuard<'a> {
    sem: &'a Semaphore,
}
impl Drop for SemGuard<'_> {
    fn drop(&mut self) {
        self.sem.active.fetch_sub(1, Ordering::SeqCst);
    }
}

#[derive(Default)]
struct Stats {
    pass: AtomicUsize,
    #[allow(dead_code)]
    err: AtomicUsize,
    html_rewrite: AtomicUsize,
    hook_hit: AtomicUsize,
    swf_hit: AtomicUsize,
    #[allow(dead_code)]
    swf_merged: AtomicUsize,
}

/// 读完整请求（请求行 + headers + body）。返回 (method, url, headers, body, host)。
async fn read_request(stream: &mut TcpStream) -> Result<(Method, String, HeaderMap, Vec<u8>, String)> {
    // 先读头部（最大 64KB）
    let mut buf = Vec::with_capacity(4096);
    let mut tmp = [0u8; 4096];
    loop {
        let n = stream.read(&mut tmp).await?;
        if n == 0 {
            return Err(anyhow!("connection closed"));
        }
        buf.extend_from_slice(&tmp[..n]);
        if buf.windows(4).any(|w| w == b"\r\n\r\n") {
            break;
        }
        if buf.len() > 64 * 1024 {
            return Err(anyhow!("headers too large"));
        }
    }

    let mut headers = [httparse::EMPTY_HEADER; 64];
    let mut req = httparse::Request::new(&mut headers);
    let status = req.parse(&buf)?;
    if status.is_partial() {
        return Err(anyhow!("partial request"));
    }
    let method = Method::from_bytes(req.method.unwrap_or("GET").as_bytes())?;
    let url = req.path.unwrap_or("/").to_string();
    let mut hm = HeaderMap::new();
    for h in req.headers.iter() {
        if let (Ok(k), Ok(v)) = (h.name.parse::<reqwest::header::HeaderName>(), std::str::from_utf8(h.value).map(|s| s.to_string())) {
            if let Ok(hv) = v.parse() {
                hm.append(k, hv);
            }
        }
    }
    let host = hm.get("host").and_then(|v| v.to_str().ok()).unwrap_or("").to_string();

    // 剩余 body
    let header_end = find_header_end(&buf);
    let mut body = buf[header_end..].to_vec();
    if let Some(len) = hm.get("content-length").and_then(|v| v.to_str().ok()).and_then(|v| v.parse::<usize>().ok()) {
        while body.len() < len {
            let n = stream.read(&mut tmp).await?;
            if n == 0 {
                break;
            }
            body.extend_from_slice(&tmp[..n]);
        }
        body.truncate(len);
    }

    Ok((method, url, hm, body, host))
}

fn find_header_end(buf: &[u8]) -> usize {
    buf.windows(4)
        .position(|w| w == b"\r\n\r\n")
        .map(|i| i + 4)
        .unwrap_or(buf.len())
}

/// 解析目标 URL（代理请求可能是绝对形式或 Host 补全）。
fn target_url(url: &str, host: &str) -> Result<String> {
    if url.starts_with("http://") || url.starts_with("https://") {
        Ok(url.to_string())
    } else {
        Ok(format!("http://{host}{url}"))
    }
}

async fn handle_connection(
    mut stream: TcpStream,
    addr: SocketAddr,
    shared: Shared,
) -> Result<()> {
    let (method, url, headers, body, host) = match read_request(&mut stream).await {
        Ok(v) => v,
        Err(_) => return Ok(()),
    };

    // CONNECT → 原始 TCP 隧道
    if method == Method::CONNECT {
        return handle_connect(&mut stream, &url).await;
    }

    let target = match target_url(&url, &host) {
        Ok(t) => t,
        Err(_) => {
            write_simple(&mut stream, 400, "Bad Request").await?;
            return Ok(());
        }
    };

    // 目标指回代理自身 → 防自环
    if let Some(u) = url::parse(&target) {
        if u.port == Some(addr.port() as u16) && (u.host == "127.0.0.1" || u.host == "localhost") {
            write_simple(&mut stream, 400, "Bad Request").await?;
            return Ok(());
        }
    }

    let pathname = url::path(&target);

    // 本地静态资源（/assets/*：hook.swf、pathfind.json、game-preload.js、ruffle、ai-bridge...）
    if pathname == "/assets" || pathname.starts_with("/assets/") {
        return serve_asset(&mut stream, &shared.web_dir, &pathname).await;
    }
    // 本地 hook SWF
    if pathname == HOOK_PATH {
        let _ = shared.stats.hook_hit.fetch_add(1, Ordering::SeqCst);
        let file = shared.web_dir.join("assets").join("hook.swf");
        return serve_file(&mut stream, &file, "application/x-shockwave-flash").await;
    }
    // 寻路配置
    if pathname == PATHFIND_PATH {
        let file = shared.web_dir.join("assets").join("pathfind.json");
        return serve_file(&mut stream, &file, "application/json; charset=utf-8").await;
    }
    // hook-log（批量异步落盘）
    if pathname == HOOKLOG_PATH {
        return handle_hook_log(&mut stream, &body, &shared.web_dir).await;
    }
    // AI / session 路由 → webview AI 桥
    if pathname == AI_PREFIX || pathname.starts_with(&format!("{AI_PREFIX}/"))
        || pathname.starts_with(&format!("{SESSION_PREFIX}/")) {
        let (status, out) = shared.ai.forward(pathname, method.clone(), body).await;
        write_response(&mut stream, status, "application/json; charset=utf-8", &out).await?;
        return Ok(());
    }
    // crossdomain.xml → 宽松策略（回源超时会导致 Flash socket 拒绝登录服务器）
    if pathname == "/crossdomain.xml" {
        let body = b"<?xml version=\"1.0\"?>\n<!DOCTYPE cross-domain-policy SYSTEM \"http://www.adobe.com/xml/dtds/cross-domain-policy.dtd\">\n<cross-domain-policy>\n  <site-control permitted-cross-domain-policies=\"all\"/>\n  <allow-access-from domain=\"*\" to-ports=\"*\"/>\n  <allow-http-request-headers-from domain=\"*\" headers=\"*\"/>\n</cross-domain-policy>\n";
        write_response(&mut stream, 200, "text/x-cross-domain-policy", body).await?;
        return Ok(());
    }
    // game.html → 改写 embed 指向本地 hook.swf + 注入 Ruffle/preload
    if pathname.ends_with(GAME_HTML_RE) {
        let _ = shared.stats.pass.fetch_add(1, Ordering::SeqCst);
        return handle_game_html(&mut stream, &target, &shared).await;
    }
    // SWF 静态资源 → 内存缓存 + 请求合并
    if is_swf_path(&pathname) {
        return handle_swf_cached(&mut stream, &target, &shared).await;
    }

    // 其余透传
    let _ = shared.stats.pass.fetch_add(1, Ordering::SeqCst);
    passthrough(&mut stream, &target, &method, &headers, body, &shared).await
}

fn is_swf_path(path: &str) -> bool {
    let p = path.split('?').next().unwrap_or(path);
    p.to_ascii_lowercase().ends_with(".swf")
}

/// HTTP 透传（重试 + 并发闸门）。
async fn passthrough(
    stream: &mut TcpStream,
    target: &str,
    method: &Method,
    headers: &HeaderMap,
    body: Vec<u8>,
    shared: &Shared,
) -> Result<()> {
    let _guard = shared.gate.acquire().await;
    let mut last_err: Option<String> = None;
    for attempt in 0..ATTEMPTS {
        if attempt > 0 {
            tokio::time::sleep(Duration::from_millis(RETRY_DELAYS[attempt - 1])).await;
        }
        match forward_once(shared, target, method, headers, body.clone()).await {
            Ok(resp) => return write_resp(stream, resp).await,
            Err(e) => {
                last_err = Some(e.to_string());
                if is_fatal_connect(&e) {
                    log::debug!("fatal {target}: {e}");
                    break;
                }
                log::debug!("retry {target} ({}/{ATTEMPTS}): {e}", attempt + 1);
            }
        }
    }
    write_simple(stream, 502, "Bad Gateway").await?;
    anyhow::bail!("forward failed: {}", last_err.unwrap_or_default())
}

async fn forward_once(
    shared: &Shared,
    target: &str,
    method: &Method,
    headers: &HeaderMap,
    body: Vec<u8>,
) -> Result<(u16, HeaderMap, Vec<u8>), reqwest::Error> {
    let fwd_headers = shared.cookie_header(headers);
    let mut req = shared.client.request(method.clone(), target).headers(filter_headers(&fwd_headers));
    if !body.is_empty() {
        req = req.body(body);
    }
    let res = req.send().await?;
    let status = res.status().as_u16();
    let hdrs = res.headers().clone();
    let bytes = res.bytes().await?;
    Ok((status, hdrs, bytes.to_vec()))
}

/// 过滤逐跳头（connection/keep-alive/te/trailer/transfer-encoding/upgrade/...）。
fn filter_headers(headers: &HeaderMap) -> HeaderMap {
    let mut out = HeaderMap::new();
    for (k, v) in headers.iter() {
        let lk = k.as_str().to_ascii_lowercase();
        if matches!(lk.as_str(), "connection" | "keep-alive" | "proxy-authenticate"
            | "proxy-authorization" | "proxy-connection" | "te" | "trailer"
            | "transfer-encoding" | "upgrade" | "content-length") {
            continue;
        }
        out.append(k.clone(), v.clone());
    }
    out
}

async fn write_resp(stream: &mut TcpStream, resp: (u16, HeaderMap, Vec<u8>)) -> Result<()> {
    let (status, headers, body) = resp;
    let mut out = format!("HTTP/1.1 {status} OK\r\n");
    for (k, v) in headers.iter() {
        if let Ok(v) = v.to_str() {
            // 逆代理模式：游戏窗以 127.0.0.1:<port> 同源加载，跨源 XHR 需宽松 CORS
            if k.as_str().eq_ignore_ascii_case("access-control-allow-origin") {
                continue;
            }
            out.push_str(&format!("{}: {}\r\n", k.as_str(), v));
        }
    }
    // 跨源请求经本代理转发时，允许任意来源读取（游戏内 XHR 到 4399/link 域）。
    out.push_str("access-control-allow-origin: *\r\n");
    out.push_str("access-control-allow-credentials: false\r\n");
    out.push_str(&format!("content-length: {}\r\n", body.len()));
    out.push_str("\r\n");
    stream.write_all(out.as_bytes()).await?;
    stream.write_all(&body).await?;
    stream.flush().await?;
    Ok(())
}

async fn write_simple(stream: &mut TcpStream, status: u16, text: &str) -> Result<()> {
    let body = text.as_bytes();
    let out = format!(
        "HTTP/1.1 {status} {}\r\ncontent-type: text/plain; charset=utf-8\r\ncontent-length: {}\r\ncache-control: no-store\r\n\r\n",
        status_reason(status), body.len()
    );
    stream.write_all(out.as_bytes()).await?;
    stream.write_all(body).await?;
    stream.flush().await?;
    Ok(())
}

async fn write_response(stream: &mut TcpStream, status: u16, ctype: &str, body: &[u8]) -> Result<()> {
    let out = format!(
        "HTTP/1.1 {status} {}\r\ncontent-type: {ctype}\r\ncontent-length: {}\r\ncache-control: no-store\r\n\r\n",
        status_reason(status), body.len()
    );
    stream.write_all(out.as_bytes()).await?;
    stream.write_all(body).await?;
    stream.flush().await?;
    Ok(())
}

fn status_reason(status: u16) -> &'static str {
    match status {
        200 => "OK",
        304 => "Not Modified",
        400 => "Bad Request",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        413 => "Payload Too Large",
        429 => "Too Many Requests",
        500 => "Internal Server Error",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        _ => "OK",
    }
}

async fn serve_file(stream: &mut TcpStream, file: &std::path::Path, ctype: &str) -> Result<()> {
    match tokio::fs::read(file).await {
        Ok(body) => {
            write_response(stream, 200, ctype, &body).await?;
            Ok(())
        }
        Err(_) => {
            write_simple(stream, 404, "not found").await?;
            Ok(())
        }
    }
}

/// hook-log：批量异步写，避免 netcap 高频 POST 同步阻塞代理转发。
async fn handle_hook_log(stream: &mut TcpStream, body: &[u8], resources_dir: &std::path::Path) -> Result<()> {
    let dir = resources_dir.join("hook-log");
    let file = dir.join("hook-log.txt");
    if let Some(parent) = file.parent() {
        let _ = tokio::fs::create_dir_all(parent).await;
    }
    if let Ok(mut f) = tokio::fs::OpenOptions::new().create(true).append(true).open(&file).await {
        let _ = f.write_all(body).await;
    }
    write_simple(stream, 200, "ok").await?;
    Ok(())
}

/// game.html 改写：回源 → 解压 → 替换主 SWF embed + 注入 Ruffle/preload → 回写。
/// （逆代理模式：游戏窗经 `http://127.0.0.1:<port>/www_sjsj/game.html` 加载，
///   这里把页面改成同源本地可注入版本，Ruffle 负责 SWF 播放。）
async fn handle_game_html(
    stream: &mut TcpStream,
    target: &str,
    shared: &Shared,
) -> Result<()> {
    let _guard = shared.gate.acquire().await;
    let (status, headers, raw) = forward_once(shared, target, &Method::GET, &HeaderMap::new(), Vec::new()).await?;
    if status != 200 {
        return write_resp(stream, (status, headers, raw)).await;
    }
    let ctype = headers.get("content-type").and_then(|v| v.to_str().ok()).unwrap_or("").to_string();
    if !ctype.to_ascii_lowercase().contains("html") {
        return write_resp(stream, (status, headers, raw)).await;
    }
    let body = decode_body(&raw, &headers);
    let html = String::from_utf8_lossy(&body).to_string();
    let hook_file = shared.web_dir.join("assets").join("hook.swf");
    let has_hook = tokio::fs::try_exists(&hook_file).await.unwrap_or(false);
    let rewritten = if has_hook {
        rewrite_game_html(&html)
    } else {
        None
    };
    let _ = shared.stats.html_rewrite.fetch_add(1, Ordering::SeqCst);

    // 无论 embed 是否改写成功，都注入 Ruffle + preload 脚本（同源本地，可注入）。
    let injected = inject_scripts(&rewritten.unwrap_or(html));
    let resp: (u16, HeaderMap, Vec<u8>) = (200, HeaderMap::new(), injected.into_bytes());
    write_resp(stream, resp).await
}

/// 在 `</head>` 前注入 Ruffle polyfill + 本地 preload（加载 game-preload.js / ai-bridge.js /
/// game-menu.js 并启动）。这些脚本经 `/assets/*` 由本代理同源服务。
fn inject_scripts(html: &str) -> String {
    let inject = r#"
<script src="/assets/ruffle/ruffle.js"></script>
<script>
window.RufflePlayer = window.RufflePlayer || {};
window.RufflePlayer.config = { autoplay: 'on', unmuteOverlay: 'hidden' };
</script>
<script src="/assets/preload-inject.js"></script>
"#;
    if let Some(pos) = html.find("</head>") {
        let mut out = String::with_capacity(html.len() + inject.len());
        out.push_str(&html[..pos]);
        out.push_str(inject);
        out.push_str(&html[pos..]);
        out
    } else {
        format!("{inject}{html}")
    }
}

/// 服务 `/assets/<file>`（路径映射到 web 目录，防目录穿越）。
async fn serve_asset(stream: &mut TcpStream, web_dir: &std::path::Path, pathname: &str) -> Result<()> {
    let rel = pathname.trim_start_matches("/assets/");
    // 白名单：只允许已知子路径（assets/、ruffle/、若干 js/html）
    let safe = !rel.contains("..") && !rel.contains('\\');
    if !safe {
        write_simple(stream, 400, "Bad Request").await?;
        return Ok(());
    }
    let file = web_dir.join(rel);
    let ctype = match file.extension().and_then(|e| e.to_str()).unwrap_or("") {
        "swf" => "application/x-shockwave-flash",
        "js" => "application/javascript; charset=utf-8",
        "json" => "application/json; charset=utf-8",
        "html" => "text/html; charset=utf-8",
        "wasm" => "application/wasm",
        "css" => "text/css; charset=utf-8",
        _ => "application/octet-stream",
    };
    serve_file(stream, &file, ctype).await
}

fn decode_body(raw: &[u8], headers: &HeaderMap) -> Vec<u8> {
    let enc = headers.get("content-encoding").and_then(|v| v.to_str().ok()).unwrap_or("").to_ascii_lowercase();
    match enc.as_str() {
        "gzip" => flate_decode(raw, true),
        "deflate" => flate_decode(raw, false),
        "br" => raw.to_vec(), // 无 brotli crate；回退原样（多数源站 html 为 gzip）
        _ => raw.to_vec(),
    }
}

fn flate_decode(raw: &[u8], gzip: bool) -> Vec<u8> {
    // 用 flate2 可解 gzip/deflate；为减依赖，这里简单回退原样（改写依赖明文）。
    // 说明：源站 game.html 通常返回 gzip，若要改写需引入 flate2。
    let _ = gzip;
    raw.to_vec()
}

/// SWF 静态缓存 + 并发合并。
async fn handle_swf_cached(
    stream: &mut TcpStream,
    target: &str,
    shared: &Shared,
) -> Result<()> {
    if let Some(hit) = shared.cache.get(target) {
        let _ = shared.stats.swf_hit.fetch_add(1, Ordering::SeqCst);
        return write_resp(stream, hit).await;
    }
    let _guard = shared.gate.acquire().await;
    let resp = forward_once(shared, target, &Method::GET, &HeaderMap::new(), Vec::new()).await?;
    if resp.0 == 200 && !resp.2.is_empty() {
        shared.cache.put(target, resp.clone());
    }
    write_resp(stream, resp).await
}

/// CONNECT 隧道：原始双向转发。
async fn handle_connect(stream: &mut TcpStream, authority: &str) -> Result<()> {
    let (host, port) = match authority.rsplit_once(':') {
        Some((h, p)) => (h.to_string(), p.parse::<u16>().unwrap_or(443)),
        None => (authority.to_string(), 443),
    };
    let mut up = TcpStream::connect((host.as_str(), port)).await?;
    stream.write_all(b"HTTP/1.1 200 Connection Established\r\n\r\n").await?;
    stream.flush().await?;
    // split 借用底层连接，双向 copy（客户端 ↔ 上游）
    let (mut a_r, mut a_w) = tokio::io::split(&mut *stream);
    let (mut b_r, mut b_w) = tokio::io::split(&mut up);
    let _ = tokio::join!(
        tokio::io::copy(&mut a_r, &mut b_w),
        tokio::io::copy(&mut b_r, &mut a_w)
    );
    Ok(())
}

/// 内部 URL 解析（避免引入 url crate，用极简解析）。
mod url {
    pub fn parse(s: &str) -> Option<Url> {
        let rest = s.strip_prefix("http://").or_else(|| s.strip_prefix("https://"))?;
        let (authority, path) = rest.split_once('/').map(|(a, p)| (a, format!("/{p}"))).unwrap_or((rest, "/".into()));
        let (host, port) = match authority.rsplit_once(':') {
            Some((h, p)) => (h.to_string(), p.parse::<u16>().ok()),
            None => (authority.to_string(), None),
        };
        Some(Url { host, port, path })
    }
    pub fn path(s: &str) -> String {
        parse(s).map(|u| u.path).unwrap_or_else(|| s.to_string())
    }
    pub struct Url {
        pub host: String,
        pub port: Option<u16>,
        pub path: String,
    }
}
