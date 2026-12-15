//! 设置存储 —— 与 `ElectronHost/src/settings-store.js` 行为等价（macOS 版）。
//! 路径：`~/Library/Application Support/小熊酱登录器/settings.json`。
//!
//! 与 Windows 版差异：API Key 不再用 DPAPI/safeStorage（Electron），改为
//! 文件 0600 权限存储。生产环境建议升级为 macOS Keychain（`keyring` crate）。
//! schema 字段名与 Windows 版一致，跨平台互通。

use serde::{Deserialize, Serialize};
use std::fs;
use std::path::PathBuf;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    pub theme: String,
    pub model: Model,
    pub vector_store_path: String,
    pub pk: Pk,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Model {
    pub id: String,
    pub name: String,
    pub provider: String,
    pub base_url: String,
    pub model: String,
    pub api_key_encrypted: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Pk {
    pub commander: PkCommander,
    pub replay: PkReplay,
    pub policy_mode: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct PkCommander {
    pub enabled: bool,
    pub rate_mode: String,
    pub event_min_interval_ms: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct PkReplay {
    pub enabled: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            theme: "current".into(),
            model: Model::default(),
            vector_store_path: String::new(),
            pk: Pk::default(),
        }
    }
}
impl Default for Model {
    fn default() -> Self {
        Self {
            id: String::new(),
            name: String::new(),
            provider: "custom".into(),
            base_url: String::new(),
            model: String::new(),
            api_key_encrypted: String::new(),
        }
    }
}
impl Default for Pk {
    fn default() -> Self {
        Self {
            commander: PkCommander::default(),
            replay: PkReplay { enabled: true },
            policy_mode: "rule".into(),
        }
    }
}
impl Default for PkReplay {
    fn default() -> Self {
        Self { enabled: true }
    }
}
impl Default for PkCommander {
    fn default() -> Self {
        Self { enabled: true, rate_mode: "auto".into(), event_min_interval_ms: 250 }
    }
}

/// 序列化键名：与 Windows settings.json 一致（camelCase）。
#[derive(Serialize, Deserialize)]
#[allow(non_snake_case)]
struct SettingsJson {
    theme: String,
    model: ModelJson,
    vectorStorePath: String,
    pk: PkJson,
}
#[derive(Serialize, Deserialize)]
#[allow(non_snake_case)]
struct ModelJson {
    id: String,
    name: String,
    provider: String,
    baseUrl: String,
    model: String,
    apiKeyEncrypted: String,
}
#[derive(Serialize, Deserialize)]
#[allow(non_snake_case)]
struct PkJson {
    commander: PkCommanderJson,
    replay: PkReplayJson,
    policyMode: String,
}
#[derive(Serialize, Deserialize)]
#[allow(non_snake_case)]
struct PkCommanderJson {
    enabled: bool,
    rateMode: String,
    eventMinIntervalMs: u64,
}
#[derive(Serialize, Deserialize)]
#[allow(non_snake_case)]
struct PkReplayJson {
    enabled: bool,
}

impl Settings {
    fn to_json(&self) -> SettingsJson {
        SettingsJson {
            theme: self.theme.clone(),
            model: ModelJson {
                id: self.model.id.clone(),
                name: self.model.name.clone(),
                provider: self.model.provider.clone(),
                baseUrl: self.model.base_url.clone(),
                model: self.model.model.clone(),
                apiKeyEncrypted: self.model.api_key_encrypted.clone(),
            },
            vectorStorePath: self.vector_store_path.clone(),
            pk: PkJson {
                commander: PkCommanderJson {
                    enabled: self.pk.commander.enabled,
                    rateMode: self.pk.commander.rate_mode.clone(),
                    eventMinIntervalMs: self.pk.commander.event_min_interval_ms,
                },
                replay: PkReplayJson { enabled: self.pk.replay.enabled },
                policyMode: self.pk.policy_mode.clone(),
            },
        }
    }

    fn from_json(j: SettingsJson) -> Self {
        Self {
            theme: if j.theme == "fresh" { "fresh".into() } else { "current".into() },
            model: Model {
                id: j.model.id,
                name: j.model.name,
                provider: j.model.provider,
                base_url: j.model.baseUrl,
                model: j.model.model,
                api_key_encrypted: j.model.apiKeyEncrypted,
            },
            vector_store_path: j.vectorStorePath,
            pk: Pk {
                commander: PkCommander {
                    enabled: j.pk.commander.enabled,
                    rate_mode: if ["auto", "hz2", "hz1", "event"].contains(&j.pk.commander.rateMode.as_str()) {
                        j.pk.commander.rateMode
                    } else {
                        "auto".into()
                    },
                    event_min_interval_ms: j.pk.commander.eventMinIntervalMs.clamp(100, 2000),
                },
                replay: PkReplay { enabled: j.pk.replay.enabled },
                policy_mode: if ["rule", "bc", "hybrid"].contains(&j.pk.policyMode.as_str()) {
                    j.pk.policyMode
                } else {
                    "rule".into()
                },
            },
        }
    }
}

pub struct SettingsStore {
    path: PathBuf,
    cache: Option<Settings>,
}

impl SettingsStore {
    pub fn new() -> Self {
        let path = crate::accounts::data_dir()
            .map(|d| d.join("settings.json"))
            .unwrap_or_else(|| PathBuf::from("settings.json"));
        Self { path, cache: None }
    }

    fn read(&mut self) -> Settings {
        if let Some(c) = &self.cache {
            return c.clone();
        }
        let value = match fs::read_to_string(&self.path) {
            Ok(raw) => serde_json::from_str::<SettingsJson>(&raw)
                .map(Settings::from_json)
                .unwrap_or_default(),
            Err(_) => Settings::default(),
        };
        self.cache = Some(value.clone());
        value
    }

    fn write(&mut self, value: &Settings) -> std::io::Result<()> {
        if let Some(parent) = self.path.parent() {
            fs::create_dir_all(parent)?;
        }
        let tmp = self.path.with_extension("json.tmp");
        let json = serde_json::to_string_pretty(&value.to_json())
            .map_err(|e| std::io::Error::new(std::io::ErrorKind::Other, e))?;
        fs::write(&tmp, json)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(&tmp, fs::Permissions::from_mode(0o600));
        }
        fs::rename(&tmp, &self.path)?;
        self.cache = Some(value.clone());
        Ok(())
    }

    /// 公开视图（不含明文密钥），对应 getPublic()。
    pub fn get_public(&mut self) -> serde_json::Value {
        let v = self.read();
        serde_json::json!({
            "theme": v.theme,
            "model": {
                "id": v.model.id,
                "name": v.model.name,
                "provider": v.model.provider,
                "baseUrl": v.model.base_url,
                "model": v.model.model,
                "hasApiKey": !v.model.api_key_encrypted.is_empty(),
            },
            "vectorStorePath": v.vector_store_path,
            "pk": {
                "commander": {
                    "enabled": v.pk.commander.enabled,
                    "rateMode": v.pk.commander.rate_mode,
                    "eventMinIntervalMs": v.pk.commander.event_min_interval_ms,
                },
                "replay": { "enabled": v.pk.replay.enabled },
                "policyMode": v.pk.policy_mode,
            },
        })
    }

    /// 运行时模型（含 API key），对应 getRuntimeModel()。
    pub fn get_runtime_model(&mut self) -> Option<serde_json::Value> {
        let v = self.read();
        if v.model.base_url.is_empty() {
            return None;
        }
        Some(serde_json::json!({
            "id": v.model.id,
            "name": v.model.name,
            "provider": v.model.provider,
            "baseUrl": v.model.base_url,
            "model": v.model.model,
            "apiKey": v.model.api_key_encrypted, // macOS：文件 0600 存，生产升级 Keychain
        }))
    }

    pub fn save(&mut self, input: serde_json::Value) -> serde_json::Value {
        let old = self.read();
        let mut next = Settings::default();
        if let Some(theme) = input.get("theme").and_then(|v| v.as_str()) {
            next.theme = if theme == "fresh" { "fresh".into() } else { "current".into() };
        }
        // 模型（单一）
        if let Some(model) = input.get("model") {
            let base_url = model.get("baseUrl").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
            if valid_base_url(&base_url) {
                let key = model.get("apiKey").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
                next.model = Model {
                    id: model.get("id").and_then(|v| v.as_str()).unwrap_or("").trim().to_string(),
                    name: model.get("name").and_then(|v| v.as_str()).unwrap_or("").trim().to_string(),
                    provider: model.get("provider").and_then(|v| v.as_str()).unwrap_or("").trim().to_string(),
                    base_url: base_url.trim_end_matches('/').to_string(),
                    model: model.get("model").and_then(|v| v.as_str()).unwrap_or("").trim().to_string(),
                    api_key_encrypted: if !key.is_empty() { key } else { old.model.api_key_encrypted.clone() },
                };
            } else {
                next.model = old.model.clone();
            }
        }
        next.vector_store_path = input.get("vectorStorePath")
            .and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
        if let Some(pk) = input.get("pk") {
            next.pk.policy_mode = pk.get("policyMode").and_then(|v| v.as_str()).unwrap_or("rule").to_string();
            if let Some(cmd) = pk.get("commander") {
                next.pk.commander.enabled = cmd.get("enabled").and_then(|v| v.as_bool()).unwrap_or(true);
                next.pk.commander.rate_mode = cmd.get("rateMode").and_then(|v| v.as_str()).unwrap_or("auto").to_string();
                next.pk.commander.event_min_interval_ms =
                    cmd.get("eventMinIntervalMs").and_then(|v| v.as_u64()).unwrap_or(250).clamp(100, 2000);
            }
        } else {
            next.pk = old.pk.clone();
        }
        let _ = self.write(&next);
        self.get_public()
    }
}

fn valid_base_url(value: &str) -> bool {
    if value.is_empty() {
        return false;
    }
    let lower = value.to_ascii_lowercase();
    (lower.starts_with("https://") || lower.starts_with("http://"))
        && !value.contains('@')
        && !value.contains('?')
        && !value.contains('#')
        && value.len() > 10
}
