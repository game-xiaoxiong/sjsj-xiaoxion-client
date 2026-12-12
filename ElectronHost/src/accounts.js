'use strict';

const { app } = require('electron');
const fs = require('fs');
const path = require('path');

// Port of AccountsStore.swift: same JSON schema {Username, Password, Note}.

function userDataFile() {
  try {
    const dir = app.getPath('userData');
    fs.mkdirSync(dir, { recursive: true });
    const u = path.join(dir, 'accounts.json');
    
    // 名称变更迁移：如果旧路径存在且新路径不存在，复制旧文件到新路径
    try {
      const oldDir = path.join(path.dirname(dir), '麦芽糖登录器');
      const oldFile = path.join(oldDir, 'accounts.json');
      if (!fs.existsSync(u) && fs.existsSync(oldFile)) {
        fs.copyFileSync(oldFile, u);
        console.log('migrated accounts from old name to ' + u);
      }
    } catch (e) {
      console.log('migrate old name accounts failed: ' + e.message);
    }
    
    return u;
  } catch (e) {
    return null;
  }
}

function seedFile() {
  // dev: ElectronHost/resources/accounts.json
  // packaged: app.asar/resources/accounts.json (same relative path via __dirname)
  const cands = [
    path.join(__dirname, '..', 'resources', 'accounts.json')
  ];
  if (process.resourcesPath) {
    cands.push(path.join(process.resourcesPath, 'accounts.json'));
    cands.push(path.join(process.resourcesPath, 'app.asar', 'resources', 'accounts.json'));
  }
  for (let i = 0; i < cands.length; i++) {
    try {
      if (fs.existsSync(cands[i])) return cands[i];
    } catch (e) {
      // keep looking
    }
  }
  return null;
}

function load() {
  const files = [];
  const u = userDataFile();
  const s = seedFile();

  // 一次性迁移：旧版把种子账号放在应用目录（resources/accounts.json 等），
  // 现统一存到 %APPDATA%\小熊酱登录器\accounts.json；AppData 还没有文件时，
  // 把应用目录那份挪过去（复制成功后不再回读应用目录）。
  if (u && !fs.existsSync(u) && s && fs.existsSync(s)) {
    try {
      fs.copyFileSync(s, u);
      console.log('migrated accounts seed to ' + u);
    } catch (e) {
      console.log('migrate accounts seed failed: ' + e.message);
    }
  }

  if (u) files.push(u);
  if (s && files.indexOf(s) < 0) files.push(s);

  for (let i = 0; i < files.length; i++) {
    try {
      if (!fs.existsSync(files[i])) continue;
      const raw = fs.readFileSync(files[i], 'utf8');
      const arr = JSON.parse(raw);
      if (Array.isArray(arr) && arr.length > 0) return arr;
    } catch (e) {
      // try next candidate
    }
  }
  return [];
}

function save(accounts) {
  const u = userDataFile();
  if (!u) return false;
  try {
    fs.writeFileSync(u, JSON.stringify(accounts, null, 2));
    return true;
  } catch (e) {
    console.log('save accounts failed: ' + e.message);
    return false;
  }
}

module.exports = { load, save };
