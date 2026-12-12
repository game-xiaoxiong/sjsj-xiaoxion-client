'use strict';

const http = require('http');
const cryptoAes = require('./crypto-aes');
const logger = require('./logger');

const UA = 'Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36';

const FRAME_URL =
  'http://ptlogin.4399.com/ptlogin/loginFrame.do?iframeid=stage_login&clientuin=0&clientkey=&pas=0&style=43&app=100&s_url=http%3A%2F%2Fsjsj.4399.com%2Fuin=&aid=100060014&pt_3rd_aid=0&ptredirect=4&havession=0&uinonetype=0&ptlang=2052&low_login_enable=1&partnerid=&pt_3rd_aid=0';

const LOGIN_URL = 'http://ptlogin.4399.com/ptlogin/login.do?v=1';
const REDIRECT_URL = 'http://ptlogin.4399.com/ptlogin/checkKidLoginUserCookie.do';
const CAPTCHA_HOST = 'ptlogin.4399.com';
const CAPTCHA_PATH = '/ptlogin/captcha.do';

const CAPTCHA_TTL_MS = 10 * 60 * 1000;

// In-flight captcha challenges: keep the ephemeral cookie jar (and captchaId)
// alive between the failed attempt, "换一张" refresh, and the manual retry.
// Keyed by username so parallel login windows (多开) don't steal each other's
// session; the login UI is single-threaded per window.
const pendingCaptchas = new Map(); // username -> { jar, captchaId, ts, attempts }
let lastCaptchaUser = null;         // most recent challenge, for refresh without a username
let captchaRefreshSeq = 0;

function delay(ms) {
  return new Promise(function (resolve) { setTimeout(resolve, ms); });
}

function parseSetCookie(str, defaultHost) {
  const parts = str.split(';');
  const nv = parts[0];
  const eq = nv.indexOf('=');
  if (eq <= 0) return null;
  const name = nv.slice(0, eq).trim();
  const value = nv.slice(eq + 1).trim();
  let domain = defaultHost;
  for (let i = 1; i < parts.length; i++) {
    const a = parts[i].trim();
    const k = a.indexOf('=');
    const key = (k >= 0 ? a.slice(0, k) : a).toLowerCase().trim();
    const val = k >= 0 ? a.slice(k + 1).trim() : '';
    if (key === 'domain' && val) domain = val.replace(/^\.+/, '');
  }
  return { name: name, value: value, domain: domain };
}

function request(opts) {
  return new Promise(function (resolve, reject) {
    const req = http.request({
      host: opts.host,
      port: opts.port || 80,
      path: opts.path,
      method: opts.method || 'GET',
      headers: opts.headers || {},
      timeout: opts.timeout || 15000
    }, function (res) {
      const chunks = [];
      res.on('data', function (c) { chunks.push(c); });
      res.on('end', function () {
        resolve({
          status: res.statusCode,
          html: Buffer.concat(chunks).toString('utf8'),
          setCookies: res.headers['set-cookie'] || []
        });
      });
    });
    req.on('timeout', function () { req.destroy(new Error('timeout')); });
    req.on('error', reject);
    if (opts.body) req.write(opts.body);
    req.end();
  });
}

function requestBuffer(opts) {
  return new Promise(function (resolve, reject) {
    const req = http.request({
      host: opts.host,
      port: opts.port || 80,
      path: opts.path,
      method: opts.method || 'GET',
      headers: opts.headers || {},
      timeout: opts.timeout || 15000
    }, function (res) {
      const chunks = [];
      res.on('data', function (c) { chunks.push(c); });
      res.on('end', function () {
        resolve({
          status: res.statusCode,
          contentType: String(res.headers['content-type'] || ''),
          setCookies: res.headers['set-cookie'] || [],
          body: Buffer.concat(chunks)
        });
      });
    });
    req.on('timeout', function () { req.destroy(new Error('timeout')); });
    req.on('error', reject);
    req.end();
  });
}

function cookieHeader(jar) {
  const parts = [];
  jar.forEach(function (c) { parts.push(c.name + '=' + c.value); });
  return parts.join('; ');
}

// --- captcha parsing (against real 4399 ptlogin responses) -------------------

// The captcha login form contains an inputCaptcha field plus
// <img src="/ptlogin/captcha.do?captchaId=captchaReq..."> — that id doubles as
// the sessionId hidden field and must be echoed back on retry.
function extractCaptchaId(html) {
  if (html.indexOf('inputCaptcha') < 0) return null;
  let m = html.match(/captcha\.do\?captchaId=([^'"\s&]+)/);
  if (m) return m[1];
  m = html.match(/id="sessionId"[^>]*value="([^"]+)"/);
  if (m) return m[1];
  m = html.match(/name="sessionId"[^>]*value="([^"]+)"/);
  if (m) return m[1];
  return null;
}

// Server pushes errors via eventHandles.__errorCallback('密码错误') — surface
// the real message instead of guessing from keywords.
function extractServerMsg(html) {
  let m = html.match(/__errorCallback\('([^']*)'\)/);
  if (m) return m[1];
  m = html.match(/__errorCallback\("([^"]*)"\)/);
  if (m) return m[1];
  m = html.match(/id="Msg"[^>]*>([^<]+)</);
  if (m && m[1].trim()) return m[1].trim();
  return null;
}

function sniffImageMime(buf) {
  if (buf.length >= 8 && buf[0] === 0x89 && buf[1] === 0x50) return 'image/png';
  if (buf.length >= 6 && buf.slice(0, 4).toString('ascii') === 'GIF8') return 'image/gif';
  if (buf.length >= 3 && buf[0] === 0xff && buf[1] === 0xd8) return 'image/jpeg';
  return 'image/png';
}

async function fetchCaptchaImage(jar, captchaId, refresh) {
  const qs = CAPTCHA_PATH +
    '?captchaId=' + encodeURIComponent(captchaId) +
    (refresh ? '&xx=' + (++captchaRefreshSeq) : '');
  const r = await requestBuffer({
    host: CAPTCHA_HOST,
    path: qs,
    method: 'GET',
    headers: {
      'User-Agent': UA,
      'Referer': FRAME_URL,
      'Cookie': cookieHeader(jar)
    },
    timeout: 15000
  });
  if (r.status !== 200 || !r.body.length) {
    throw new Error('captcha http ' + r.status);
  }
  // captcha.do sets USESSIONID — keep it in the jar so the login retry carries
  // the same session the challenge was issued under.
  for (let i = 0; i < r.setCookies.length; i++) {
    const c = parseSetCookie(r.setCookies[i], CAPTCHA_HOST);
    if (c) jar.set(c.name, c);
  }
  const ct = r.contentType.split(';')[0].trim();
  const mime = ct.indexOf('image/') === 0 ? ct : sniffImageMime(r.body);
  return 'data:' + mime + ';base64,' + r.body.toString('base64');
}

// --- ptlogin flow (port of LoginService.swift, + manual captcha support) ------

async function frameInit(jar) {
  // Step 1: GET loginFrame.do to initialize cookies for THIS login only
  try {
    const u = new URL(FRAME_URL);
    const r = await request({
      host: u.hostname,
      path: u.pathname + u.search,
      method: 'GET',
      headers: { 'User-Agent': UA },
      timeout: 15000
    });
    for (let i = 0; i < r.setCookies.length; i++) {
      const c = parseSetCookie(r.setCookies[i], u.hostname);
      if (c) jar.set(c.name, c);
    }
  } catch (e) {
    // Swift also ignores frame-init failures and proceeds to login
  }
}

function buildPairs(username, password, captcha) {
  const encPw = cryptoAes.encryptAESForPtlogin(password);
  const pairs = [
    'loginFrom=uframe',
    'postLoginHandler=default',
    'layoutSelfAdapting=true',
    'externalLogin=qq',
    'displayMode=popup',
    'layout=vertical',
    'bizId=1202000640',
    'appId=kid_sjsj',
    'gameId=',
    'redirectUrl=' + encodeURIComponent(REDIRECT_URL),
    'sessionId=' + encodeURIComponent(captcha ? captcha.sessionId : ''),
    'mainDivId=embed_login_div',
    'includeFcmInfo=false',
    'level=8',
    'regLevel=8',
    'sec=1',
    'password=' + encodeURIComponent(encPw),
    'iframeId=stage_login',
    'username=' + encodeURIComponent(username),
    'autoLogin=on'
  ];
  if (captcha) {
    // The captcha form additionally carries css + the user-entered code.
    pairs.push('css=');
    pairs.push('inputCaptcha=' + encodeURIComponent(captcha.code));
  }
  return { encPw: encPw, body: pairs.join('&') };
}

// Port of LoginService.swift: two-step ptlogin flow with an ephemeral cookie jar
// (fresh Map per login — never reuse another account's session).
// opts (optional): { sessionId, code } — retry carrying a manually entered captcha.
async function invokePtlogin(username, password, opts) {
  opts = opts || {};
  const wantCaptchaRetry = !!opts.sessionId && opts.code !== undefined && opts.code !== null;

  const encPw = cryptoAes.encryptAESForPtlogin(password);
  if (!encPw) {
    return { ok: false, error: 'password encryption failed', cookies: {} };
  }

  let jar;
  let usePending = false;
  const pending = pendingCaptchas.get(username);
  if (wantCaptchaRetry && pending && (Date.now() - pending.ts) < CAPTCHA_TTL_MS) {
    // Same challenge: keep the frame cookies so captchaId stays valid.
    jar = pending.jar;
    usePending = true;
  } else {
    jar = new Map();
    if (pending) pendingCaptchas.delete(username);
    await frameInit(jar);
  }

  await delay(100);

  // Step 2: POST login.do
  const built = buildPairs(username, password, usePending ? {
    sessionId: String(opts.sessionId),
    code: String(opts.code)
  } : null);
  const body = built.body;

  let html = '';
  let reqError = null;
  let lastRespCookies = [];
  try {
    const u = new URL(LOGIN_URL);
    const r = await request({
      host: u.hostname,
      path: u.pathname + u.search,
      method: 'POST',
      headers: {
        'User-Agent': UA,
        'Referer': 'http://ptlogin.4399.com/ptlogin/loginFrame.do',
        'Content-Type': 'application/x-www-form-urlencoded',
        'Content-Length': Buffer.byteLength(body),
        'Cookie': cookieHeader(jar)
      },
      body: body,
      timeout: 35000
    });
    html = r.html;
    lastRespCookies = [];
    for (let i = 0; i < r.setCookies.length; i++) {
      const c = parseSetCookie(r.setCookies[i], u.hostname);
      if (c) {
        jar.set(c.name, c);
        lastRespCookies.push(c);
      }
    }
  } catch (e) {
    reqError = e;
  }

  if (reqError && !html) {
    return {
      ok: false,
      error: reqError.message === 'timeout' ? 'login timeout' : ('login request failed: ' + reqError.message),
      cookies: {}
    };
  }

  // Collect cookies: jar (both responses, in order), then fill from last response,
  // then prefer Set-Cookie auth values from the last response (most authoritative).
  const cookies = {};
  jar.forEach(function (c) { cookies[c.name] = c.value; });
  for (let i = 0; i < lastRespCookies.length; i++) {
    const c = lastRespCookies[i];
    if (cookies[c.name] === undefined) cookies[c.name] = c.value;
  }
  for (let i = 0; i < lastRespCookies.length; i++) {
    const c = lastRespCookies[i];
    if (c.name === 'Pauth' || c.name === 'Uauth' || c.name === 'Xauth') {
      cookies[c.name] = c.value;
    }
  }

  const hasAuth = cookies.Pauth !== undefined || cookies.Uauth !== undefined || cookies.Xauth !== undefined;
  if (hasAuth) {
    const authNames = ['Pauth', 'Uauth', 'Xauth'].filter(function (n) { return cookies[n] !== undefined; });
    console.log('ptlogin ok user=' + username + ' auth=' + authNames.sort().join(','));
    pendingCaptchas.delete(username);
    return { ok: true, error: null, cookies: cookies };
  }

  const serverMsg = extractServerMsg(html);
  const captchaId = extractCaptchaId(html);

  if (captchaId) {
    // 4399 demands a captcha for this attempt → hand the image to the UI so the
    // user can type it in manually, and keep the jar for the retry.
    let image = null;
    let fetchError = null;
    try {
      image = await fetchCaptchaImage(jar, captchaId, false);
    } catch (e) {
      fetchError = e.message;
      console.log('ptlogin captcha image fetch failed: ' + e.message);
    }
    pendingCaptchas.set(username, {
      jar: jar, captchaId: captchaId, ts: Date.now(),
      attempts: (usePending && pending) ? pending.attempts + 1 : 0
    });
    lastCaptchaUser = username;
    const attempts = pendingCaptchas.get(username).attempts;
    let error = serverMsg || null;
    if (!error && wantCaptchaRetry && usePending) error = '验证码错误，请重新输入';
    if (!error && wantCaptchaRetry && !usePending) error = '验证码已过期，已获取新验证码，请重新输入';
    if (!error) error = '4399 要求输入验证码后才能登录';
    if (attempts >= 3) error += '（已输错 ' + attempts + ' 次，连续失败可能触发账号限制）';
    if (fetchError) error += '（验证码图片获取失败：' + fetchError + '）';
    console.log('ptlogin captcha required user=' + username + ' captchaId=' + captchaId +
      (wantCaptchaRetry ? ' (retry, code rejected)' : ''));
    return {
      ok: false,
      needCaptcha: true,
      captchaId: captchaId,
      image: image,
      error: error,
      cookies: cookies
    };
  }

  pendingCaptchas.delete(username);

  const dumpPath = logger.tmpFile('ptlogin_fail_' + username + '.html');
  try { require('fs').writeFileSync(dumpPath, html); } catch (e) { /* ignore */ }

  let error = serverMsg || 'no auth cookies';
  if (!serverMsg) {
    if (html.indexOf('忘记密码') >= 0 || html.indexOf('验证码') >= 0) {
      error = '账号或密码错误（频繁登录可能触发限制，请稍后再试）';
    }
  }
  console.log('ptlogin fail user=' + username + ': ' + error + ' htmlLen=' + html.length);
  return { ok: false, error: error, cookies: cookies };
}

// "换一张": official refresh is a re-GET of captcha.do with the same captchaId
// and a cache-busting xx counter (UniLoginChangPIC on 4399's own login page).
// username is optional — falls back to the most recent challenge.
function refreshCaptcha(username) {
  return (async function () {
    const key = username || lastCaptchaUser;
    const pending = key ? pendingCaptchas.get(key) : null;
    if (!pending || (Date.now() - pending.ts) >= CAPTCHA_TTL_MS) {
      return { ok: false, error: '验证码已过期，请重新登录' };
    }
    try {
      const image = await fetchCaptchaImage(pending.jar, pending.captchaId, true);
      return { ok: true, image: image, captchaId: pending.captchaId };
    } catch (e) {
      return { ok: false, error: '换一张失败：' + e.message };
    }
  })();
}

module.exports = {
  invokePtlogin: invokePtlogin,
  refreshCaptcha: refreshCaptcha,
  // exported for offline tests against recorded 4399 responses
  extractCaptchaId: extractCaptchaId,
  extractServerMsg: extractServerMsg
};
