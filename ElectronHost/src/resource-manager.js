'use strict';

// SWF 资源清单管理（动态资源缓冲已于 2026-11-08 移除）：
//   - 文件清单 flashsource/swf-manifest.json：每个 key 记录 resVersion/etag/size，
//     供「更新资源文件」手动刷新时逐条校验（下载静态资源用）；
//   - 刷新 refresh()：抓 game.html → 逐条 HEAD 校验 → 补全下载 → 清扫无主文件；
//   - 每周四第一次启动自动刷新 maybeWeeklyRefresh()。
//
// 游戏运行期的 SWF 一律回源（不再读本地 flashsource，见 swf-proxy.js）。

const fs = require('fs');
const path = require('path');
const http = require('http');
const zlib = require('zlib');

const DEFAULT_ORIGIN = 'http://sjsj-client.wanwan4399.com';
const GAME_HTML_PATH = '/www_sjsj/game.html';

const FETCH_TIMEOUT_MS = 10000;
const FETCH_ATTEMPTS = 3;
const FETCH_RETRY_DELAYS = [250, 800];
const CONCURRENT = 5;
const MAX_BODY_BYTES = 64 * 1024 * 1024;

let origin = DEFAULT_ORIGIN;
let host = '';
let hostPort = ''; // host[:port]，拼 URL 用（测试时 origin 可能带端口）
let appRoot = '';  // 应用根 flashsource/（dev: ElectronHost/flashsource，打包: resources/app/flashsource）
let writeRoot = ''; // 清单与文件的写入根
let roots = [];    // 读取顺序：先写入根，再应用根（预置种子）
let manifestFile = '';
let logFn = function () {};

let manifest = null;
let storeIndex = new Map(); // key -> 本地文件绝对路径（多根时先命中者优先）
let updating = false;
let progress = null;

function log(msg) {
  try { logFn(msg); } catch (e) { /* ignore */ }
}

function ymd(d) {
  const m = String(d.getMonth() + 1).padStart(2, '0');
  const day = String(d.getDate()).padStart(2, '0');
  return d.getFullYear() + '-' + m + '-' + day;
}

// --- URL / key 规则 ---------------------------------------------------------
// key: /www_sjsj/<相对路径>，其中版本目录 /www_sjsj/<8位以上数字>/ 被剥掉，
// 这样同一个文件在任何 resVersion 下都对应同一条记录、同一份本地文件。

function normalizePath(p) {
  return p.replace(/^\/www_sjsj\/\d{8,}\//, '/www_sjsj/');
}

function versionInPath(p) {
  const m = /^\/www_sjsj\/(\d{8,})\//.exec(p);
  return m ? m[1] : null;
}

// key + resVersion -> 完整 URL（?v= 按原记录的写法补/不补）
function buildUrl(key, resVersion, hasV) {
  let p = key;
  if (resVersion) p = key.replace('/www_sjsj/', '/www_sjsj/' + resVersion + '/');
  let url = 'http://' + (hostPort || host) + p;
  if (hasV && resVersion) url += '?v=' + resVersion;
  return url;
}

// key <-> 相对路径：key 去掉 /www_sjsj/ 前缀后就是 flashsource/ 下的真实路径
function keyToRel(key) {
  return key.replace(/^\/www_sjsj\//, '');
}

function relToKey(rel) {
  return '/www_sjsj/' + rel.split(path.sep).join('/');
}

function isSafeRel(rel) {
  return !!rel && !/(^|\/)\.\.(\/|$)/.test(rel) && !path.isAbsolute(rel);
}

function newEntry(hasV) {
  return {
    v: !!hasV, state: 'unknown', observed: false, lastSeen: 0, lastOk: 0,
    url: null, rv: null, etag: null, lastModified: null, size: 0
  };
}

// --- manifest ----------------------------------------------------------------

function emptyManifest() {
  return {
    origin: origin,
    host: host,
    resVersion: null,
    gameVersion: null,
    entries: {},
    retired: {}, // 换版本号改名后废弃的旧 key
    lastRefresh: null,
    lastThursday: null
  };
}

async function loadManifest() {
  const candidates = [manifestFile];
  for (let i = 0; i < roots.length; i++) candidates.push(path.join(roots[i], 'swf-manifest.json'));
  for (let i = 0; i < candidates.length; i++) {
    try {
      const raw = await fs.promises.readFile(candidates[i], 'utf8');
      const m = JSON.parse(raw);
      if (m && m.entries && typeof m.entries === 'object') return m;
    } catch (e) { /* 不存在或损坏 → 试下一个位置 */ }
  }
  return emptyManifest();
}

// 2026-12-15 网络波动修复：原 saveSync 是 writeFileSync + JSON.stringify，同步
// 阻塞主进程事件循环——多开时 6 个游戏窗口的实时包转发与本文件写入排在同一个
// 事件循环上，阻塞瞬间所有窗口一起抖。运行期改防抖异步写（300ms 合并多次变更）；
// 退出路径的 saveSync()（main.js before-quit）保留同步落盘兜底。
//
// 自愈性：即使退出瞬间与在途异步写竞争导致清单损坏/丢最后一拍，loadManifest
// 解析失败会回退空清单，scanStore 会按磁盘上的真实文件重建条目，不影响使用。
const SAVE_DEBOUNCE_MS = 300;
let saveTimer = null;
let saveWriting = false;  // 是否有异步写在途
let saveQueued = false;   // 在途写期间又要求保存 → 写完后补一次

function writeManifestAsync() {
  if (!manifestFile || !manifest) return;
  let data;
  try { data = JSON.stringify(manifest, null, 1); } catch (e) { return; }
  const file = manifestFile;
  saveWriting = true;
  fs.promises.writeFile(file, data).then(saveDone, saveDone);
  function saveDone() {
    saveWriting = false;
    if (saveQueued) { saveQueued = false; writeManifestAsync(); }
  }
}

function saveDebounced() {
  if (!manifestFile || !manifest) return;
  if (saveWriting) { saveQueued = true; return; } // 在途写完成后会用最新 manifest 补写
  if (saveTimer !== null) return;
  saveTimer = setTimeout(function () {
    saveTimer = null;
    writeManifestAsync();
  }, SAVE_DEBOUNCE_MS);
}

function saveSync() {
  if (!manifestFile || !manifest) return;
  if (saveTimer !== null) { clearTimeout(saveTimer); saveTimer = null; }
  saveQueued = false;
  try {
    fs.writeFileSync(manifestFile, JSON.stringify(manifest, null, 1));
  } catch (e) { /* ignore */ }
}

async function walkSwf(dirp, cb) {
  let items = [];
  try { items = await fs.promises.readdir(dirp, { withFileTypes: true }); } catch (e) { return; }
  for (let i = 0; i < items.length; i++) {
    const it = items[i];
    const p = path.join(dirp, it.name);
    if (it.isDirectory()) await walkSwf(p, cb);
    else if (it.isFile()) await cb(p);
  }
}

// 扫描各根下的真实文件 → storeIndex（key -> 绝对路径）；
// 清单里没有的文件补建条目（预置/手工放入的文件因此立刻可用）
async function scanStore() {
  storeIndex = new Map();
  let added = 0;
  for (let r = 0; r < roots.length; r++) {
    const root = roots[r];
    await walkSwf(root, async function (file) {
      const name = path.basename(file);
      if (/\.swf\.tmp$/i.test(name)) { // 崩溃残留
        try { await fs.promises.unlink(file); } catch (e) { /* ignore */ }
        return;
      }
      if (!/\.swf$/i.test(name)) return;
      const rel = path.relative(root, file).split(path.sep).join('/');
      if (!isSafeRel(rel)) return;
      const key = relToKey(rel);
      if (storeIndex.has(key)) return; // 写入根排在前面，先命中者优先
      storeIndex.set(key, file);
      if (!manifest.entries[key]) {
        manifest.entries[key] = newEntry(false);
        added++;
      }
    });
  }
  log('store scanned: ' + storeIndex.size + ' files' + (added ? ' (+' + added + ' keys)' : ''));
}

// --- init --------------------------------------------------------------------

function canWrite(dirp) {
  try {
    fs.mkdirSync(dirp, { recursive: true });
    const probe = path.join(dirp, '.write-probe');
    fs.writeFileSync(probe, 'ok');
    fs.unlinkSync(probe);
    return true;
  } catch (e) {
    return false;
  }
}

async function init(opts) {
  opts = opts || {};
  origin = opts.origin || process.env.MAIYATANG_ORIGIN || DEFAULT_ORIGIN;
  const u = new URL(origin);
  host = u.hostname;
  hostPort = u.host;
  logFn = opts.log || logFn;

  appRoot = opts.sourceDir || path.join(__dirname, '..', 'flashsource');
  if (canWrite(appRoot)) {
    writeRoot = appRoot;
    roots = [appRoot];
  } else {
    // 应用目录只读（Program Files 之类）→ 文件落到 userData，应用根的预置文件只读备用
    writeRoot = path.join(opts.userData, 'flashsource');
    if (!canWrite(writeRoot)) throw new Error('flashsource 目录不可写: ' + writeRoot);
    roots = [writeRoot, appRoot];
    log('flashsource 不可写，回退 userData: ' + writeRoot);
  }
  manifestFile = path.join(writeRoot, 'swf-manifest.json');

  manifest = await loadManifest();
  manifest.origin = origin;
  manifest.host = host;
  await scanStore();
  log('init done; origin=' + origin + ' dir=' + writeRoot
    + ' entries=' + Object.keys(manifest.entries).length
    + ' stored=' + storeIndex.size + ' resVersion=' + (manifest.resVersion || '-'));
}

// --- HTTP 工具 ---------------------------------------------------------------

function decodeBody(buf, encoding) {
  try {
    if (encoding === 'gzip') return zlib.gunzipSync(buf);
    if (encoding === 'deflate') return zlib.inflateSync(buf);
  } catch (e) { /* fall through */ }
  return buf;
}

function requestOnce(target, method, extraHeaders) {
  return new Promise(function (resolve, reject) {
    let u;
    try { u = new URL(target); } catch (e) { return reject(e); }
    const headers = Object.assign({
      'user-agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/87.0.4280.141 Safari/537.36',
      'accept': '*/*',
      'accept-encoding': 'gzip, deflate',
      'connection': 'close'
    }, extraHeaders || {});
    const req = http.request({
      hostname: u.hostname,
      port: u.port || 80,
      path: u.pathname + u.search,
      method: method,
      headers: headers
    }, function (res) {
      const chunks = [];
      let size = 0;
      res.on('data', function (c) {
        if (method === 'HEAD') return;
        size += c.length;
        if (size > MAX_BODY_BYTES) { req.destroy(new Error('body too large')); return; }
        chunks.push(c);
      });
      res.on('end', function () {
        resolve({
          status: res.statusCode,
          headers: res.headers,
          body: Buffer.concat(chunks)
        });
      });
      res.on('error', reject);
    });
    req.setTimeout(FETCH_TIMEOUT_MS, function () { req.destroy(new Error('timeout')); });
    req.on('error', reject);
    req.end();
  });
}

async function request(target, method, extraHeaders) {
  let lastErr = null;
  for (let i = 0; i < FETCH_ATTEMPTS; i++) {
    if (i > 0) {
      await new Promise(function (r) { setTimeout(r, FETCH_RETRY_DELAYS[i - 1]); });
    }
    try {
      return await requestOnce(target, method, extraHeaders);
    } catch (e) {
      lastErr = e; // 只重试网络类错误，HTTP 状态码是最终结果
    }
  }
  throw lastErr;
}

async function fetchGameHtml() {
  const r = await request(origin + GAME_HTML_PATH, 'GET');
  if (r.status !== 200) throw new Error('game.html HTTP ' + r.status);
  const text = decodeBody(r.body, r.headers['content-encoding']).toString('utf8');
  const ver = /resVersion\s*=\s*'([^']+)'/.exec(text);
  const gameVer = /flashvars\.version\s*=\s*"([^"]+)"/.exec(text);
  if (!ver) throw new Error('game.html 未找到 resVersion');
  return { resVersion: ver[1], gameVersion: gameVer ? gameVer[1] : null };
}

// HEAD 探活；服务器不支持 HEAD 时退回 Range GET（1 字节）
async function probe(url, etag) {
  const headers = {};
  if (etag) headers['if-none-match'] = etag;
  let r;
  try {
    r = await request(url, 'HEAD', headers);
  } catch (e) {
    return { error: e.message };
  }
  if (r.status === 405 || r.status === 501 || r.status === 403) {
    try {
      r = await request(url, 'GET', Object.assign({ 'range': 'bytes=0-0' }, headers));
    } catch (e) {
      return { error: e.message };
    }
    if (r.status === 200) return { status: 200, headers: r.headers, full: r };
  }
  return { status: r.status, headers: r.headers };
}

async function storeFile(key, url, headers, body) {
  const rel = keyToRel(key);
  if (!isSafeRel(rel)) throw new Error('unsafe swf path: ' + key);
  const file = path.join(writeRoot, rel);
  await fs.promises.mkdir(path.dirname(file), { recursive: true });
  await fs.promises.writeFile(file + '.tmp', body);
  await fs.promises.rename(file + '.tmp', file);
  storeIndex.set(key, file);

  let e = manifest.entries[key];
  if (!e) {
    e = newEntry(/(^|[?&])v=/.test(new URL(url).search));
    manifest.entries[key] = e;
  }
  e.rv = versionInPath(new URL(url).pathname) || null;
  e.etag = headers.etag || null;
  e.lastModified = headers['last-modified'] || null;
  e.size = body.length;
  return e;
}

function emit() {
  if (typeof module.exports.onProgress === 'function') {
    try { module.exports.onProgress(progress); } catch (e) { /* ignore */ }
  }
}

function setProgress(p) {
  progress = p;
  emit();
}

// --- refresh -----------------------------------------------------------------

// 单个条目：按 当前 resVersion → 旧记录 URL 的顺序探测，200 即落库。
async function refreshOne(key, entry, ctx) {
  const oldVer = ctx.oldGameVersion;
  const newVer = ctx.gameVersion;
  const cands = [];

  // 文件名带旧游戏版本号的（Loading_2_379_0_143824.swf 之类）先换新号
  let curKey = key;
  if (oldVer && newVer && oldVer !== newVer) {
    const suffix = '_' + oldVer.replace(/\./g, '_') + '.swf';
    if (key.slice(-suffix.length).toLowerCase() === suffix.toLowerCase()) {
      curKey = key.slice(0, -suffix.length) + '_' + newVer.replace(/\./g, '_') + '.swf';
    }
  }
  cands.push(buildUrl(curKey, ctx.resVersion, entry.v));
  if (curKey !== key) cands.push(buildUrl(key, ctx.resVersion, entry.v));
  if (entry.url && entry.url !== cands[0]) cands.push(entry.url);

  for (let i = 0; i < cands.length; i++) {
    const url = cands[i];
    const urlKey = normalizePath(new URL(url).pathname);
    const ver = versionInPath(new URL(url).pathname);
    const local = storeIndex.get(urlKey);
    const localEntry = manifest.entries[urlKey];
    const sameVersion = local && localEntry && localEntry.rv === ver;

    // 已是当前版本的本地文件：只校验（HEAD + etag），一致就跳过下载
    if (sameVersion) {
      const p = await probe(url, localEntry.etag || undefined);
      if (p.error) return { result: 'error', error: p.error, key: urlKey };
      if (p.status === 304) return { result: 'upToDate', key: urlKey, url: url };
      if (p.status === 200) {
        const remoteEtag = p.headers && p.headers.etag;
        const remoteLen = p.headers && p.headers['content-length'];
        if (remoteEtag && remoteEtag === localEntry.etag) return { result: 'upToDate', key: urlKey, url: url };
        if (!remoteEtag && remoteLen && Number(remoteLen) === localEntry.size) {
          return { result: 'upToDate', key: urlKey, url: url };
        }
        // 内容变了 → 走下载
      } else if (p.status === 404 || p.status === 410) {
        continue; // 这个候选没了，试下一个
      } else {
        return { result: 'error', error: 'HTTP ' + p.status, key: urlKey };
      }
    }

    // 下载（缺文件 / 版本变了 / 内容变了 / 本地没有 etag 可比）
    let got = null;
    try {
      got = await request(url, 'GET');
    } catch (e) {
      return { result: 'error', error: e.message, key: urlKey };
    }
    if (got.status === 200 && got.body && got.body.length) {
      const body = decodeBody(got.body, got.headers['content-encoding']);
      await storeFile(urlKey, url, got.headers, body);
      return { result: 'downloaded', key: urlKey, url: url, size: body.length };
    }
    if (got.status === 404 || got.status === 410) continue;
    return { result: 'error', error: 'HTTP ' + got.status, key: urlKey };
  }
  return { result: 'missing' };
}

// 清扫写入根里 manifest 已不引用的 .swf（换版本号改名后的旧文件等）
async function sweep() {
  if (!manifest || !writeRoot) return;
  const referenced = new Set();
  const keys = Object.keys(manifest.entries);
  for (let i = 0; i < keys.length; i++) referenced.add(keyToRel(keys[i]));

  let removed = 0;
  await walkSwf(writeRoot, async function (file) {
    const name = path.basename(file);
    if (!/\.swf(\.tmp)?$/i.test(name)) return;
    const rel = path.relative(writeRoot, file).split(path.sep).join('/');
    if (/\.swf$/i.test(name) && referenced.has(rel)) return;
    try {
      await fs.promises.unlink(file);
      removed++;
      storeIndex.delete(relToKey(rel));
    } catch (e) { /* ignore */ }
  });
  if (removed) log('sweep: removed ' + removed + ' orphan swf');
}

async function refresh(opts) {
  opts = opts || {};
  if (!manifest) return { ok: false, error: '资源管理器未初始化' };
  if (updating) return { ok: false, error: '正在更新中，请稍候' };

  updating = true;
  const reason = opts.reason || 'manual';
  const summary = { ok: false, reason: reason, total: 0, downloaded: 0, upToDate: 0, missing: 0, failed: 0, resVersion: manifest.resVersion };
  setProgress({ phase: 'gamehtml', done: 0, total: 0, current: '' });

  try {
    const info = await fetchGameHtml();
    summary.resVersion = info.resVersion;
    log('refresh(' + reason + '): resVersion=' + info.resVersion + ' gameVersion=' + (info.gameVersion || '-'));

    const ctx = {
      resVersion: info.resVersion,
      gameVersion: info.gameVersion,
      oldGameVersion: manifest.gameVersion
    };
    const keys = Object.keys(manifest.entries);
    summary.total = keys.length;
    setProgress({ phase: 'download', done: 0, total: keys.length, current: '' });

    let done = 0;
    let idx = 0;

    async function worker() {
      while (idx < keys.length) {
        const key = keys[idx++];
        const entry = manifest.entries[key];
        if (!entry) continue;
        const shortName = key.slice(key.lastIndexOf('/') + 1);
        setProgress({ phase: 'download', done: done, total: keys.length, current: shortName });

        let r;
        try {
          r = await refreshOne(key, entry, ctx);
        } catch (e) {
          r = { result: 'error', error: e.message };
        }

        if (r.result === 'downloaded' || r.result === 'upToDate') {
          // 换版本号后文件名变了 → 落到新 key（storeFile 已建条目），观察记账并入
          const targetKey = (r.key && manifest.entries[r.key]) ? r.key : key;
          const e2 = manifest.entries[targetKey] || entry;
          e2.state = 'ok';
          e2.url = r.url;
          e2.lastOk = Date.now();
          if (e2 !== entry) {
            if (entry.observed) e2.observed = true;
            e2.lastSeen = Math.max(e2.lastSeen || 0, entry.lastSeen || 0);
            if (manifest.entries[key] === entry) delete manifest.entries[key];
            manifest.retired = manifest.retired || {};
            manifest.retired[key] = 1; // 旧名不再由种子复活
          }
          if (r.result === 'downloaded') summary.downloaded++;
          else summary.upToDate++;
        } else if (r.result === 'missing') {
          entry.state = 'missing';
          summary.missing++;
        } else {
          summary.failed++;
          log('refresh err ' + key + ': ' + (r.error || ''));
        }
        done++;
        setProgress({ phase: 'download', done: done, total: keys.length, current: shortName });
      }
    }

    const workers = [];
    for (let i = 0; i < CONCURRENT; i++) workers.push(worker());
    await Promise.all(workers);

    // 改名/条目搬迁后的旧文件在这里清掉
    await sweep();

    manifest.resVersion = info.resVersion;
    manifest.gameVersion = info.gameVersion || manifest.gameVersion;
    summary.ok = true;
    manifest.lastRefresh = {
      at: Date.now(),
      reason: reason,
      ok: true,
      total: summary.total,
      downloaded: summary.downloaded,
      upToDate: summary.upToDate,
      missing: summary.missing,
      failed: summary.failed,
      resVersion: info.resVersion
    };
    saveDebounced();
    log('refresh done: ' + JSON.stringify(manifest.lastRefresh));
    return summary;
  } catch (e) {
    summary.error = e.message;
    manifest.lastRefresh = { at: Date.now(), reason: reason, ok: false, error: e.message };
    saveDebounced();
    log('refresh failed: ' + e.message);
    return summary;
  } finally {
    updating = false;
    setProgress({ phase: 'done', done: summary.total, total: summary.total, current: '' , summary: summary });
  }
}

// 每周四（getDay()===4）第一次启动刷新一次文件列表
async function maybeWeeklyRefresh() {
  if (!manifest) return null;
  const d = new Date();
  if (d.getDay() !== 4) return null;
  const today = ymd(d);
  if (manifest.lastThursday === today) return null;
  manifest.lastThursday = today; // 记在刷新开始前：今天只触发一次
  saveDebounced();
  log('thursday auto refresh triggered');
  return refresh({ reason: 'thursday' });
}

// --- status ------------------------------------------------------------------

function status() {
  if (!manifest) return { ready: false };
  const entries = Object.keys(manifest.entries);
  const curVer = manifest.resVersion;
  let stored = 0;   // 本地有当前 resVersion 的字节（严格模式下真正可用）
  let stale = 0;    // 本地有文件但版本对不上（刷新后残留）
  let observedMissing = 0; // 游戏运行时请求过、但本地还没有的（点「更新资源文件」补）
  for (let i = 0; i < entries.length; i++) {
    const key = entries[i];
    const entry = manifest.entries[key];
    const hasFile = storeIndex.has(key);
    if (hasFile && (!curVer || !entry.rv || entry.rv === curVer)) {
      stored++;
    } else {
      if (hasFile) stale++;
      if (entry.observed) observedMissing++;
    }
  }
  const lr = manifest.lastRefresh;
  return {
    ready: true,
    dir: writeRoot,
    host: host,
    resVersion: manifest.resVersion,
    gameVersion: manifest.gameVersion,
    total: entries.length,
    stored: stored,
    missing: entries.length - stored,
    stale: stale,
    observedMissing: observedMissing,
    lastRefresh: lr,
    lastThursday: manifest.lastThursday,
    updating: updating,
    progress: progress
  };
}

module.exports = {
  init: init,
  refresh: refresh,
  maybeWeeklyRefresh: maybeWeeklyRefresh,
  status: status,
  saveSync: saveSync,
  onProgress: null
};
