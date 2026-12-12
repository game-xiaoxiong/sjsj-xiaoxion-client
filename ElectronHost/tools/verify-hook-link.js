'use strict';

// 验证"通过 swf 链接更新"：本地代理按链接提供 /www_sjsj/myt/hook.swf，
// 这里从 HTTP 链接实际取回字节，和 src/hook/dist/hook.swf 比对 SHA-256，
// 确认游戏加载到的就是刚编译的产物（不是缓存/打包版旧 SWF）。
//   node tools/verify-hook-link.js
const fs = require('fs');
const http = require('http');
const crypto = require('crypto');
const path = require('path');
const resources = require('../src/resource-manager');
const proxy = require('../src/swf-proxy');

function get(url) {
  return new Promise(function (resolve, reject) {
    // 代理拒绝"目标指回自身"的请求（防自环），所以要带游戏站点的 Host 头，
    // 模拟游戏页面里 https://sjsj-client.wanwan4399.com/www_sjsj/myt/hook.swf 的加载。
    http.get(url, { headers: { host: 'sjsj-client.wanwan4399.com' } }, function (res) {
      const chunks = [];
      res.on('data', function (c) { chunks.push(c); });
      res.on('end', function () {
        resolve({ status: res.statusCode, headers: res.headers, body: Buffer.concat(chunks) });
      });
    }).on('error', reject);
  });
}

function sha(buf) { return crypto.createHash('sha256').update(buf).digest('hex'); }

(async function () {
  await resources.init({ userData: path.join(__dirname, '.verify-hook-link'), log: function () {} });
  const port = await proxy.start({ resource: resources, log: function () {} });
  const url = 'http://127.0.0.1:' + port + '/www_sjsj/myt/hook.swf';
  try {
    const res = await get(url);
    const local = fs.readFileSync(proxy._internals.HOOK_FILE);
    const ok = res.status === 200 && res.body.length === local.length && sha(res.body) === sha(local);
    console.log('URL       : ' + url);
    console.log('HTTP      : ' + res.status + '  bytes=' + res.body.length
      + '  cache-control=' + res.headers['cache-control']);
    console.log('local file: ' + proxy._internals.HOOK_FILE + '  bytes=' + local.length);
    console.log('sha256    : ' + sha(res.body));
    console.log(ok ? 'PASS hook.swf 链接提供的是最新编译产物' : 'FAIL hook.swf 链接与本地产物不一致');
    process.exitCode = ok ? 0 : 1;
  } catch (e) {
    console.error('FAIL ' + (e && e.stack || e));
    process.exitCode = 1;
  } finally {
    proxy.stop();
  }
})();
