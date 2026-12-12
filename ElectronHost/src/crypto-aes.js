'use strict';

const crypto = require('crypto');

const PASSPHRASE = 'lzYW5qaXVqa';

function md5Of(bufs) {
  const h = crypto.createHash('md5');
  for (let i = 0; i < bufs.length; i++) h.update(bufs[i]);
  return h.digest();
}

// OpenSSL "Salted__" compatible AES-256-CBC encryption (EVP_BytesToKey with MD5).
// 4399 ptlogin requires exactly this format — ported from CryptoHelper.swift.
function encryptAESForPtlogin(plaintext) {
  const salt = crypto.randomBytes(8);
  const pass = Buffer.from(PASSPHRASE, 'utf8');

  let keyMat = Buffer.alloc(0);
  let prev = Buffer.alloc(0);
  while (keyMat.length < 48) {
    const digest = md5Of([prev, pass, salt]);
    keyMat = Buffer.concat([keyMat, digest]);
    prev = digest;
  }

  const key = keyMat.slice(0, 32);
  const iv = keyMat.slice(32, 48);
  const cipher = crypto.createCipheriv('aes-256-cbc', key, iv);
  const enc = Buffer.concat([
    cipher.update(Buffer.from(plaintext, 'utf8')),
    cipher.final()
  ]);

  return Buffer.concat([
    Buffer.from('Salted__', 'utf8'),
    salt,
    enc
  ]).toString('base64');
}

module.exports = { encryptAESForPtlogin };
