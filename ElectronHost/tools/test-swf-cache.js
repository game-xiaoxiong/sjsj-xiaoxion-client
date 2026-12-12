'use strict';
// SWF 内存缓存 + 请求合并 专项测试（多开去重）：
//   1) 顺序两次同 URL → 第二次缓存命中，回源只 1 次
//   2) If-None-Match 命中 etag → 304
//   3) 并发同 URL → 合并为一次回源
//   node tools/test-swf-cache.js

const http = require('http');
const proxy = require('../src/swf-proxy');

let originSwfHits = 0;
let originBarHits = 0;
const origin = http.createServer(function (req, res) {
  if (req.url === '/www_sjsj/foo.swf') {
    originSwfHits++;
    res.writeHead(200, { 'content-type': 'application/x-shockwave-flash', 'etag': '"swf-1"' });
    res.end('SWF-BYTES-1234567890');
    return;
  }
  if (req.url === '/www_sjsj/bar.swf') {
    originBarHits++;
    res.writeHead(200, { 'content-type': 'application/x-shockwave-flash', 'etag': '"bar-1"' });
    res.end('BAR-BYTES-ABCDEF');
    return;
  }
  res.writeHead(404); res.end('nope');
});

// 模拟 Chromium 显式代理：连接 proxy 端口，请求行用绝对形式 URL（指向 origin）
function get(proxyPort, targetUrl, headers) {
  return new Promise(function (resolve, reject) {
    const req = http.request({
      hostname: '127.0.0.1', port: proxyPort,
      path: targetUrl, // 绝对形式
      method: 'GET', headers: headers || {}, agent: false
    }, function (res) {
      const chunks = [];
      res.on('data', function (c) { chunks.push(c); });
      res.on('end', function () { resolve({ status: res.statusCode, headers: res.headers, body: Buffer.concat(chunks) }); });
    });
    req.on('error', reject); req.end();
  });
}

(async function () {
  await new Promise(function (r) { origin.listen(0, '127.0.0.1', r); });
  const oPort = origin.address().port;
  const p = await proxy.start({ log: function () {} });
  const url = 'http://127.0.0.1:' + oPort + '/www_sjsj/foo.swf';
  let pass = 0, fail = 0;
  function check(name, fn) {
    try { fn(); pass++; console.log('  PASS ' + name); }
    catch (e) { fail++; console.log('  FAIL ' + name + ' :: ' + e.message); }
  }

  console.log('[swf-cache] 顺序两次同 URL');
  const r1 = await get(p, url);
  check('第一次 200 + 字节', function () {
    if (r1.status !== 200 || r1.body.toString() !== 'SWF-BYTES-1234567890') throw new Error('got ' + r1.status + ' ' + r1.body);
  });
  const r2 = await get(p, url);
  check('第二次 200 + 字节（缓存命中）', function () {
    if (r2.status !== 200 || r2.body.toString() !== 'SWF-BYTES-1234567890') throw new Error('got ' + r2.status + ' ' + r2.body);
  });
  check('回源只发生 1 次', function () {
    if (originSwfHits !== 1) throw new Error('hits=' + originSwfHits);
  });

  console.log('[swf-cache] etag 条件请求');
  const r3 = await get(p, url, { 'if-none-match': '"swf-1"' });
  check('If-None-Match 命中 → 304', function () {
    if (r3.status !== 304) throw new Error('got ' + r3.status);
  });

  console.log('[swf-cache] 并发同 URL 合并（缓存 miss 时）');
  const barUrl = 'http://127.0.0.1:' + oPort + '/www_sjsj/bar.swf';
  const rs = await Promise.all([get(p, barUrl), get(p, barUrl), get(p, barUrl)]);
  check('并发 3 个都 200 + 字节', function () {
    rs.forEach(function (r) {
      if (r.status !== 200 || r.body.toString() !== 'BAR-BYTES-ABCDEF') throw new Error('got ' + r.status + ' ' + r.body);
    });
  });
  check('并发仍只回源 1 次（合并）', function () {
    if (originBarHits !== 1) throw new Error('+hits=' + originBarHits);
  });

  const stats = proxy.getStats();
  console.log('stats=' + JSON.stringify(stats));

  proxy.stop(); origin.close();
  console.log('---');
  console.log(fail === 0 ? 'ALL PASS (' + pass + ')' : 'FAILED ' + fail + ' / ' + (pass + fail));
  process.exit(fail === 0 ? 0 : 1);
})().catch(function (e) { console.error('FATAL', e); process.exit(1); });
