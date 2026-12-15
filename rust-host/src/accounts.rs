//! 账号存储 —— 与 `ElectronHost/src/accounts.js` 行为等价。
//!
//! macOS 路径：`~/Library/Application Support/小熊酱登录器/accounts.json`
//! 同一 JSON schema `[{ Username, Password, Note }]`，与 Windows 版互通。

use anyhow::Result;
use serde::{Deserialize, Serialize};
use std::fs;
use std::path::{Path, PathBuf};

/// 一条账号记录。字段名与 Windows 版一致（大写开头），跨平台可互读。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Account {
    #[serde(rename = "Username")]
    pub username: String,
    #[serde(rename = "Password")]
    pub password: String,
    #[serde(rename = "Note")]
    pub note: String,
}

/// 返回账号存储目录（macOS App Support），并确保目录存在。
pub fn data_dir() -> Option<PathBuf> {
    let base = dirs::data_dir()?;
    let dir = base.join("小熊酱登录器");
    fs::create_dir_all(&dir).ok()?;
    Some(dir)
}

/// 主存储文件：`<AppSupport>/小熊酱登录器/accounts.json`。
pub fn accounts_file() -> Option<PathBuf> {
    data_dir().map(|d| d.join("accounts.json"))
}

/// 读取账号列表（文件不存在/损坏 → 空列表）。
pub fn load() -> Vec<Account> {
    let Some(path) = accounts_file() else {
        return Vec::new();
    };
    match fs::read_to_string(&path) {
        Ok(raw) => serde_json::from_str::<Vec<Account>>(&raw).unwrap_or_default(),
        Err(_) => Vec::new(),
    }
}

/// 原子写入账号列表（先写临时文件再 rename，避免进程崩溃时写坏）。
pub fn save(list: &[Account]) -> Result<()> {
    let Some(path) = accounts_file() else {
        anyhow::bail!("no accounts data dir");
    };
    let json = serde_json::to_string_pretty(list)?;
    let tmp = path.with_extension("json.tmp");
    fs::write(&tmp, json)?;
    fs::rename(&tmp, &path)?;
    Ok(())
}

/// 从随包种子（resources/accounts.json，可选）一次性迁移。
/// 仅当主文件不存在时复制，与 accounts.js 的迁移逻辑一致。
pub fn migrate_seed(seed: &Path) -> Result<()> {
    let Some(dest) = accounts_file() else {
        return Ok(());
    };
    if !dest.exists() && seed.exists() {
        fs::copy(seed, &dest)?;
        log::info!("migrated accounts seed to {}", dest.display());
    }
    Ok(())
}
