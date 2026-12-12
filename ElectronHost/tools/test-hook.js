'use strict';

// hook 功能集成测试：
//   1. game.html 改写（含 gzip、条件头剥离、非 game.html 不动）
//   2. /www_sjsj/myt/hook.swf 本地路由（含 MYT_HOOK=0 关闭）
//   3. 严格本地 SWF 分流不受影响
// 运行：node tools/test-hook.js

const assert = require('assert');
const http = require('http');
const zlib = require('zlib');
const fs = require('fs');
const path = require('path');

const proxy = require('../src/swf-proxy.js');

const EMBED_SNIPPET = [
  '               swfobject.embedSWF(',
  '                    resVersion + "/Loading_2_379_0_143824.swf", "flashContent", ',
  '                    "1000", "560", ',
  '                    swfVersionStr, xiSwfUrlStr, ',
  '                    flashvars, params, attributes);'
].join('\n');

const FIXTURE = '<!DOCTYPE html><html><head><script>\nvar resVersion = "2026093017";\n' +
  EMBED_SNIPPET + '\n</scr' + 'ipt></head><body>game</body></html>';

let passed = 0;
let failed = 0;

function check(name, fn) {
  try {
    fn();
    passed++;
    console.log('  PASS ' + name);
  } catch (e) {
    failed++;
    console.log('  FAIL ' + name + ' :: ' + e.message);
  }
}

function get(port, urlPath, headers) {
  // 显式代理语义：发绝对形式 URL（Chromium 也这么发）
  const abs = /^https?:\/\//i.test(urlPath) ? urlPath : 'http://127.0.0.1' + urlPath;
  return new Promise(function (resolve, reject) {
    const req = http.request({
      hostname: '127.0.0.1',
      port: port,
      path: abs,
      method: 'GET',
      headers: headers || {}
    }, function (res) {
      const chunks = [];
      res.on('data', function (c) { chunks.push(c); });
      res.on('end', function () {
        resolve({ status: res.statusCode, headers: res.headers, body: Buffer.concat(chunks) });
      });
    });
    req.on('error', reject);
    req.setTimeout(8000, function () { req.destroy(new Error('client timeout')); });
    req.end();
  });
}

async function main() {
  // --- 1. rewriteGameHtml 单元 ------------------------------------------------
  console.log('[unit] rewriteGameHtml');
  const rw = proxy._internals.rewriteGameHtml;
  const out = rw(FIXTURE);
  check('改写主 SWF embed', function () {
    assert.ok(out.indexOf('"myt/hook.swf"') >= 0);
    assert.ok(out.indexOf('Loading_2_379_0_143824.swf') < 0);
  });
  check('其余内容原样保留', function () {
    assert.strictEqual(out.replace('"myt/hook.swf"', 'resVersion + "/Loading_2_379_0_143824.swf"'), FIXTURE);
  });
  check('无 embed 特征返回 null', function () {
    assert.strictEqual(rw('<html>nothing</html>'), null);
  });

  // --- 2. mock 源站 ----------------------------------------------------------
  const originSeen = { conditional: null };
  const origin = http.createServer(function (req, res) {
    if (req.url === '/www_sjsj/game.html') {
      originSeen.conditional = req.headers['if-none-match'] || null;
      const buf = zlib.gzipSync(Buffer.from(FIXTURE, 'utf8'));
      res.writeHead(200, {
        'content-type': 'text/html; charset=utf-8',
        'content-encoding': 'gzip',
        'etag': '"origin-etag-1"',
        'content-length': buf.length
      });
      res.end(buf);
      return;
    }
    if (req.url === '/www_sjsj/other.html') {
      const buf = zlib.gzipSync(Buffer.from('<html>other</html>'));
      res.writeHead(200, {
        'content-type': 'text/html',
        'content-encoding': 'gzip',
        'etag': '"other-etag"'
      });
      res.end(buf);
      return;
    }
    if (req.url === '/www_sjsj/foo.swf') {
      // 动态资源缓冲已移除：SWF 一律回源，不再读本地 flashsource
      res.writeHead(200, { 'content-type': 'application/x-shockwave-flash', 'etag': '"origin-sfw"' });
      res.end('ORIGIN-SWF-BYTES');
      return;
    }
    res.writeHead(404);
    res.end('origin-404');
  });
  await new Promise(function (r) { origin.listen(0, '127.0.0.1', r); });
  const originPort = origin.address().port;

  await proxy.start({ log: function () {} });
  const port = proxy.getPort();

  // --- 3. 集成 ---------------------------------------------------------------
  console.log('[proxy] game.html 改写');
  const g = await get(port, 'http://127.0.0.1:' + originPort + '/www_sjsj/game.html', { 'if-none-match': '"client-etag"' });
  check('200 + 可解出改写后的 HTML', function () {
    assert.strictEqual(g.status, 200);
    const s = g.body.toString('utf8');
    assert.ok(s.indexOf('"myt/hook.swf"') >= 0, 'embed 应指向 myt/hook.swf');
    assert.ok(s.indexOf('Loading_2_379_0_143824.swf') < 0, '不应再引用原 Loading');
  });
  check('content-length 与实体一致', function () {
    assert.strictEqual(Number(g.headers['content-length']), g.body.length);
  });
  check('cache-control no-store', function () {
    assert.strictEqual(g.headers['cache-control'], 'no-store');
  });
  check('不再透传 content-encoding', function () {
    assert.ok(!g.headers['content-encoding']);
  });
  check('向源站剥离条件请求头', function () {
    assert.strictEqual(originSeen.conditional, null);
  });

  console.log('[proxy] hook.swf 路由');
  const hookDist = path.join(__dirname, '..', 'src', 'hook', 'dist', 'hook.swf');
  const hk = await get(port, 'http://127.0.0.1:' + originPort + '/www_sjsj/myt/hook.swf');
  check('200 + shockwave-flash', function () {
    assert.strictEqual(hk.status, 200);
    assert.strictEqual(hk.headers['content-type'], 'application/x-shockwave-flash');
  });
  check('字节 = src/hook/dist/hook.swf', function () {
    const want = fs.readFileSync(hookDist);
    assert.ok(hk.body.equals(want), 'hook.swf 字节不一致（先跑 src/hook/build.sh）');
  });
  process.env.MYT_HOOK = '0';
  const hkOff = await get(port, 'http://127.0.0.1:' + originPort + '/www_sjsj/myt/hook.swf');
  check('MYT_HOOK=0 时 404', function () {
    assert.strictEqual(hkOff.status, 404);
  });
  const gOff = await get(port, 'http://127.0.0.1:' + originPort + '/www_sjsj/game.html');
  check('MYT_HOOK=0 时 game.html 不改写', function () {
    assert.ok(gOff.body.toString('utf8').indexOf('Loading_2_379_0_143824.swf') >= 0);
  });
  delete process.env.MYT_HOOK;

  console.log('[proxy] 其它路径不受影响');
  const o = await get(port, 'http://127.0.0.1:' + originPort + '/www_sjsj/other.html');
  check('非 game.html 透传（gzip 原样）', function () {
    assert.strictEqual(o.headers['content-encoding'], 'gzip');
    assert.strictEqual(zlib.gunzipSync(o.body).toString('utf8'), '<html>other</html>');
  });
  const swf = await get(port, 'http://127.0.0.1:' + originPort + '/www_sjsj/foo.swf');
  check('SWF 回源透传（不再读本地 flashsource）', function () {
    assert.strictEqual(swf.status, 200);
    assert.strictEqual(swf.body.toString(), 'ORIGIN-SWF-BYTES');
  });

  const stats = proxy.getStats();
  check('统计计数', function () {
    assert.strictEqual(stats.htmlRewrite, 1, 'htmlRewrite=' + stats.htmlRewrite);
    assert.ok(stats.hookHit >= 1, 'hookHit=' + stats.hookHit);
    assert.ok(stats.hookMiss >= 1, 'hookMiss=' + stats.hookMiss);
  });

  proxy.stop();
  origin.close();

  console.log('---');
  console.log(failed === 0 ? 'ALL PASS (' + passed + ')' : 'FAILED ' + failed + ' / ' + (passed + failed));
  process.exit(failed === 0 ? 0 : 1);
}

main().catch(function (e) {
  console.error('FATAL', e);
  process.exit(1);
});
