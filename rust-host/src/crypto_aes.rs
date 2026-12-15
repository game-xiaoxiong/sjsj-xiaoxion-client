//! 4399 ptlogin 密码加密 —— 与 `ElectronHost/src/crypto-aes.js` 逐字节等价。
//!
//! OpenSSL "Salted__" 兼容的 AES-256-CBC（EVP_BytesToKey + MD5）。
//! 4399 ptlogin 要求这个精确格式，否则服务端解不出密码。
//!
//! 格式：`"Salted__" (8B) + salt (8B) + AES-256-CBC(plaintext)`，整体 Base64。
//! 密钥/IV 由 EVP_BytesToKey 生成：
//!   D_i = MD5(D_{i-1} + pass + salt)，拼接直到 48 字节（前 32 = key，后 16 = iv）。

use aes::cipher::{BlockEncryptMut, KeyIvInit};
use base64::Engine as _;
use md5::{Digest, Md5};
use rand::RngCore as _;

/// `cbc::Encryptor<Aes256>`（cipher 0.4 的 cbc 0.1 别名）。
type Aes256CbcEnc = cbc::Encryptor<aes::Aes256>;

/// 4399 写死在客户端里的口令（来自 CryptoHelper.swift / crypto-aes.js）。
const PASSPHRASE: &[u8] = b"lzYW5qaXVqa";
const SALTED_MAGIC: &[u8] = b"Salted__";

/// EVP_BytesToKey：D_i = MD5(D_{i-1} + pass + salt)，直到 key+iv 长度（48B）。
fn evp_bytes_to_key(pass: &[u8], salt: &[u8]) -> Vec<u8> {
    let mut key_mat = Vec::with_capacity(48);
    let mut prev: Vec<u8> = Vec::new();
    while key_mat.len() < 48 {
        let mut hasher = Md5::new();
        hasher.update(&prev);
        hasher.update(pass);
        hasher.update(salt);
        let digest = hasher.finalize();
        key_mat.extend_from_slice(&digest);
        prev = digest.to_vec();
    }
    key_mat
}

/// `encryptAESForPtlogin(plaintext) -> base64("Salted__" + salt + AES-CBC(pt))`
pub fn encrypt_aes_for_ptlogin(plaintext: &str) -> Option<String> {
    let mut salt = [0u8; 8];
    rand::rng().fill_bytes(&mut salt);

    let key_mat = evp_bytes_to_key(PASSPHRASE, &salt);
    let (key, iv) = key_mat.split_at(32);

    // AES-256-CBC + PKCS7（OpenSSL 默认填充）。
    let cipher = Aes256CbcEnc::new(key.into(), iv.into());
    let mut buf = plaintext.as_bytes().to_vec();
    let enc = cipher.encrypt_padded_vec_mut::<aes::cipher::block_padding::Pkcs7>(&mut buf);

    let mut out = Vec::with_capacity(SALTED_MAGIC.len() + salt.len() + enc.len());
    out.extend_from_slice(SALTED_MAGIC);
    out.extend_from_slice(&salt);
    out.extend_from_slice(&enc);

    Some(base64::engine::general_purpose::STANDARD.encode(&out))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 结构自检：产物以 "Salted__" 开头，Base64 可解码，长度 = 16(魔数+salt) + 16(n) 的倍数。
    #[test]
    fn roundtrip_shape() {
        let out = encrypt_aes_for_ptlogin("password123").expect("encrypt");
        let raw = base64::engine::general_purpose::STANDARD
            .decode(&out)
            .expect("base64");
        assert_eq!(&raw[..8], SALTED_MAGIC);
        // 密文部分（raw[16..]）必须是 16 字节块
        assert_eq!((raw.len() - 16) % 16, 0);
        // 同一明文不同 salt → 密文不同（随机 salt）
        let out2 = encrypt_aes_for_ptlogin("password123").expect("encrypt");
        assert_ne!(out, out2);
    }

    /// 逐字节等价校验：固定 salt=[0..8] + 明文 "password123"，产物必须与
    /// crypto-aes.js 的 Node 参考完全一致（4399 服务端据此解出密码）。
    #[test]
    fn byte_exact_with_js_reference() {
        let salt = [0u8, 1, 2, 3, 4, 5, 6, 7];
        let key_mat = evp_bytes_to_key(PASSPHRASE, &salt);
        let (key, iv) = key_mat.split_at(32);
        assert_eq!(
            hex(&key),
            "9f745986d18098d3813cbf939dbe927161be304dbf25e7365a76e05893de6599"
        );
        assert_eq!(hex(&iv), "846d182f06d89919cd6412daea815439");

        let cipher = Aes256CbcEnc::new(key.into(), iv.into());
        let mut buf = b"password123".to_vec();
        let enc = cipher.encrypt_padded_vec_mut::<aes::cipher::block_padding::Pkcs7>(&mut buf);
        assert_eq!(hex(&enc), "4b07d8fe3b0d4bad68e563f159aa55b3");

        // 完整产物 = base64("Salted__" + salt + enc)
        let mut out = Vec::new();
        out.extend_from_slice(SALTED_MAGIC);
        out.extend_from_slice(&salt);
        out.extend_from_slice(&enc);
        assert_eq!(
            base64::engine::general_purpose::STANDARD.encode(&out),
            "U2FsdGVkX18AAQIDBAUGB0sH2P47DUutaOVj8VmqVbM="
        );
    }

    fn hex(b: &[u8]) -> String {
        b.iter().map(|x| format!("{x:02x}")).collect()
    }
}
