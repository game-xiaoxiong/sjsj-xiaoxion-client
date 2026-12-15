//! 4399 ptlogin 登录流程 —— 与 `ElectronHost/src/login-service.js` 行为等价。
//!
//! 两步：
//!   1. GET `loginFrame.do` 初始化本次登录的 cookie；
//!   2. POST `login.do`，密码用 OpenSSL "Salted__" AES-256-CBC（[`crypto_aes`]）加密；
//!   3. 检查响应 Set-Cookie 是否含 `Pauth`/`Uauth`/`Xauth`（认证成功）；
//!      否则若响应含 `inputCaptcha` → 拉取验证码图片，交由用户手输后重试。
//!
//! 与 JS 一致，用本地 `HashMap` 当 cookie jar（每次登录独立、不串账号），
//! 逐条从 Set-Cookie 头收集（含 Domain 归并）。reqwest 仅作 HTTP 传输。

use crate::crypto_aes::encrypt_aes_for_ptlogin;
use anyhow::{anyhow, Result};
use reqwest::header::{HeaderMap, HeaderValue, CONTENT_TYPE, REFERER, USER_AGENT};
use reqwest::Client;
use std::collections::HashMap;

const UA: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15";

const FRAME_URL: &str = "http://ptlogin.4399.com/ptlogin/loginFrame.do?iframeid=stage_login&clientuin=0&clientkey=&pas=0&style=43&app=100&s_url=http%3A%2F%2Fsjsj.4399.com%2Fuin=&aid=100060014&pt_3rd_aid=0&ptredirect=4&havession=0&uinonetype=0&ptlang=2052&low_login_enable=1&partnerid=&pt_3rd_aid=0";
const LOGIN_URL: &str = "http://ptlogin.4399.com/ptlogin/login.do?v=1";
const REDIRECT_URL: &str = "http://ptlogin.4399.com/ptlogin/checkKidLoginUserCookie.do";
const CAPTCHA_HOST: &str = "ptlogin.4399.com";
const CAPTCHA_PATH: &str = "/ptlogin/captcha.do";

/// 登录结果。`need_captcha` 为真时附带 `image`（data:image/...;base64）与 `captcha_id`。
#[derive(Debug, Clone, Default)]
pub struct LoginResult {
    pub ok: bool,
    pub error: Option<String>,
    pub need_captcha: bool,
    pub captcha_id: Option<String>,
    pub image: Option<String>,
    pub cookies: HashMap<String, String>,
}

/// 客户端登录句柄（持有一个 reqwest Client，cookie 用本地 jar 管理）。
pub struct LoginService {
    client: Client,
}

impl LoginService {
    pub fn new() -> Result<Self> {
        let client = Client::builder().default_headers(default_headers()).build()?;
        Ok(Self { client })
    }

    /// 主流程。`captcha` 为 Some((sessionId, code)) 时表示用户已手输验证码，重试携带。
    pub async fn invoke(&self, username: &str, password: &str,
                        captcha: Option<(&str, &str)>) -> LoginResult {
        let enc_pw = match encrypt_aes_for_ptlogin(password) {
            Some(v) => v,
            None => return LoginResult::err("password encryption failed"),
        };

        let mut jar: HashMap<String, (String, String)> = HashMap::new(); // name -> (value, domain)

        // 步骤 1：GET loginFrame.do（失败也继续，与 Swift/JS 一致）
        let _ = self.frame_init(&mut jar).await;

        // 步骤 2：POST login.do
        let body = build_pairs(username, &enc_pw, captcha);
        let html = match self.post_login(&body, &mut jar).await {
            Ok(h) => h,
            Err(e) => return LoginResult::err(&format!("login request failed: {e}")),
        };

        let cookies = jar_snapshot(&jar);
        let has_auth = cookies.contains_key("Pauth")
            || cookies.contains_key("Uauth")
            || cookies.contains_key("Xauth");
        if has_auth {
            return LoginResult::ok(cookies);
        }

        // 验证码分支：响应含 inputCaptcha
        if let Some(captcha_id) = extract_captcha_id(&html) {
            let image = self.fetch_captcha_image(&mut jar, &captcha_id, false).await;
            return LoginResult {
                ok: false,
                error: Some("4399 要求输入验证码后才能登录".into()),
                need_captcha: true,
                captcha_id: Some(captcha_id),
                image,
                cookies,
            };
        }

        let server_msg = extract_server_msg(&html);
        let error = server_msg.unwrap_or_else(|| "no auth cookies".into());
        LoginResult::err(&error)
    }

    /// 换一张验证码（同 captchaId 重新 GET captcha.do，xx 防缓存）。
    pub async fn refresh_captcha(&self, captcha_id: &str) -> Result<String> {
        let mut jar: HashMap<String, (String, String)> = HashMap::new();
        self.fetch_captcha_image(&mut jar, captcha_id, true).await
            .ok_or_else(|| anyhow!("captcha fetch failed"))
    }

    async fn frame_init(&self, jar: &mut HashMap<String, (String, String)>) -> Result<()> {
        let res = self.client.get(FRAME_URL).send().await?;
        collect_set_cookie(res.headers(), jar);
        let _ = res.bytes().await?;
        Ok(())
    }

    async fn post_login(&self, body: &str,
                        jar: &mut HashMap<String, (String, String)>) -> Result<String> {
        let res = self.client
            .post(LOGIN_URL)
            .header(REFERER, "http://ptlogin.4399.com/ptlogin/loginFrame.do")
            .header(CONTENT_TYPE, "application/x-www-form-urlencoded")
            .body(body.to_owned())
            .send().await?;
        collect_set_cookie(res.headers(), jar);
        Ok(res.text().await?)
    }

    async fn fetch_captcha_image(&self, jar: &mut HashMap<String, (String, String)>,
                                 captcha_id: &str, refresh: bool) -> Option<String> {
        static SEQ: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
        let n = SEQ.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let qs = if refresh {
            format!("{CAPTCHA_PATH}?captchaId={captcha_id}&xx={n}")
        } else {
            format!("{CAPTCHA_PATH}?captchaId={captcha_id}")
        };
        let url = format!("http://{CAPTCHA_HOST}{qs}");
        let cookie_hdr = cookie_header(jar);
        let res = self.client.get(&url)
            .header(REFERER, FRAME_URL)
            .header("Cookie", cookie_hdr)
            .send().await.ok()?;
        collect_set_cookie(res.headers(), jar);
        let bytes = res.bytes().await.ok()?;
        if bytes.is_empty() {
            return None;
        }
        Some(format!("data:image/png;base64,{}", base64_encode(&bytes)))
    }
}

fn default_headers() -> HeaderMap {
    let mut h = HeaderMap::new();
    h.insert(USER_AGENT, HeaderValue::from_static(UA));
    h
}

fn base64_encode(b: &[u8]) -> String {
    use base64::Engine as _;
    base64::engine::general_purpose::STANDARD.encode(b)
}

/// 解析 Set-Cookie 头并写入 jar（name -> (value, domain)），与 parseSetCookie 一致。
fn collect_set_cookie(headers: &HeaderMap, jar: &mut HashMap<String, (String, String)>) {
    let vals = headers.get_all(reqwest::header::SET_COOKIE);
    for v in vals {
        let Some(raw) = v.to_str().ok() else { continue };
        if let Some(c) = parse_set_cookie(raw) {
            jar.insert(c.name.clone(), (c.value, c.domain));
        }
    }
}

struct SetCookie {
    name: String,
    value: String,
    domain: String,
}

fn parse_set_cookie(str: &str) -> Option<SetCookie> {
    let mut parts = str.split(';');
    let nv = parts.next()?;
    let (name, value) = nv.split_once('=')?;
    let name = name.trim().to_string();
    let value = value.trim().to_string();
    if name.is_empty() {
        return None;
    }
    let mut domain = String::new();
    for p in parts {
        let p = p.trim();
        if let Some((k, v)) = p.split_once('=') {
            if k.trim().eq_ignore_ascii_case("domain") {
                domain = v.trim().trim_start_matches('.').to_string();
            }
        }
    }
    Some(SetCookie { name, value, domain })
}

fn cookie_header(jar: &HashMap<String, (String, String)>) -> String {
    jar.iter()
        .map(|(k, (v, _))| format!("{k}={v}"))
        .collect::<Vec<_>>()
        .join("; ")
}

fn jar_snapshot(jar: &HashMap<String, (String, String)>) -> HashMap<String, String> {
    jar.iter().map(|(k, (v, _))| (k.clone(), v.clone())).collect()
}

fn build_pairs(username: &str, enc_pw: &str, captcha: Option<(&str, &str)>) -> String {
    let mut pairs: Vec<(String, String)> = vec![
        ("loginFrom".into(), "uframe".into()),
        ("postLoginHandler".into(), "default".into()),
        ("layoutSelfAdapting".into(), "true".into()),
        ("externalLogin".into(), "qq".into()),
        ("displayMode".into(), "popup".into()),
        ("layout".into(), "vertical".into()),
        ("bizId".into(), "1202000640".into()),
        ("appId".into(), "kid_sjsj".into()),
        ("gameId".into(), String::new()),
        ("redirectUrl".into(), REDIRECT_URL.into()),
        ("sessionId".into(), captcha.map(|c| c.0).unwrap_or("").into()),
        ("mainDivId".into(), "embed_login_div".into()),
        ("includeFcmInfo".into(), "false".into()),
        ("level".into(), "8".into()),
        ("regLevel".into(), "8".into()),
        ("sec".into(), "1".into()),
        ("password".into(), enc_pw.into()),
        ("iframeId".into(), "stage_login".into()),
        ("username".into(), username.into()),
        ("autoLogin".into(), "on".into()),
    ];
    if let Some((_, code)) = captcha {
        pairs.push(("css".into(), String::new()));
        pairs.push(("inputCaptcha".into(), code.into()));
    }
    pairs.iter()
        .map(|(k, v)| format!("{}={}", url_encode(k), url_encode(v)))
        .collect::<Vec<_>>()
        .join("&")
}

/// encodeURIComponent 兼容（RFC3986 unreserved 不转义，空格 → %20）。
fn url_encode(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'!' | b'~'
            | b'*' | b'\'' | b'(' | b')' => out.push(b as char),
            b' ' => out.push_str("%20"),
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}

/// 从响应 HTML 提取验证码 id（与 login-service.js extractCaptchaId 一致）。
fn extract_captcha_id(html: &str) -> Option<String> {
    if !html.contains("inputCaptcha") {
        return None;
    }
    // /ptlogin/captcha.do?captchaId=xxx 或 id="sessionId" value="xxx"
    regex_capture(html, r#"captcha\.do\?captchaId=([^'"\s&]+)"#)
        .or_else(|| regex_capture(html, r#"id="sessionId"[^>]*value="([^"]+)""#))
        .or_else(|| regex_capture(html, r#"name="sessionId"[^>]*value="([^"]+)""#))
}

/// 提取服务端错误文案 `__errorCallback('...')` 或 `id="Msg">...`。
fn extract_server_msg(html: &str) -> Option<String> {
    let pats = [
        r#"__errorCallback\('([^']*)'\)"#,
        r#"__errorCallback\("([^"]*)"\)"#,
        r#"id="Msg"[^>]*>([^<]+)<"#,
    ];
    for p in pats {
        if let Some(s) = regex_capture(html, p) {
            if !s.is_empty() {
                return Some(s.trim().to_string());
            }
        }
    }
    None
}

/// 极简正则捕获（避免引入 regex 重依赖）：找 pattern 中第一个捕获组。
/// 仅支持形如 `prefix([^X]+)suffix` 的单字符取反捕获，足够覆盖上述固定模式。
fn regex_capture(text: &str, pattern: &str) -> Option<String> {
    let open = pattern.find('(')?;
    let close = pattern[open..].find(')')? + open;
    let prefix = &pattern[..open];
    let capture = &pattern[open + 1..close];
    let suffix = &pattern[close + 1..];

    let neg_char: Option<char> = capture
        .strip_prefix("[^")
        .and_then(|s| s.strip_suffix('+').or_else(|| s.strip_suffix('*')))
        .and_then(|s| s.chars().next());

    let text_chars: Vec<char> = text.chars().collect();
    let mut i = 0;
    while i < text_chars.len() {
        if text[i..].starts_with(prefix) {
            let mut j = i + prefix.chars().count();
            let mut val = String::new();
            while j < text_chars.len() {
                let c = text_chars[j];
                let ok = match neg_char {
                    Some(neg) => c != neg,
                    None => c != '"' && c != '\'' && c != '&' && c != ' ' && c != '<',
                };
                if !ok {
                    break;
                }
                val.push(c);
                j += 1;
            }
            if text[j..].starts_with(suffix) && !val.is_empty() {
                return Some(val);
            }
        }
        i += 1;
    }
    None
}

impl LoginResult {
    fn ok(cookies: HashMap<String, String>) -> Self {
        Self { ok: true, error: None, need_captcha: false, captcha_id: None, image: None, cookies }
    }
    fn err(e: &str) -> Self {
        Self { ok: false, error: Some(e.into()), need_captcha: false, captcha_id: None, image: None, cookies: HashMap::new() }
    }
}
