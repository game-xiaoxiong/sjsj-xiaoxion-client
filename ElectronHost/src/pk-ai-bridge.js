'use strict';

// Keep Flash requests same-origin, like hook-log and pathfind. Never send PK
// observations to the game origin when the local AI service is unavailable.
const http = require('http');
const https = require('https');
const PREFIX = '/www_sjsj/myt/pk-ai';
const LIMIT = 2 * 1024 * 1024;
const ROUTES = new Set(['/start', '/step', '/finish', '/status']);

function reply(res, code, value) {
  if (res.writableEnded || res.destroyed) return;
  const body = Buffer.from(JSON.stringify(value));
  res.writeHead(code, { 'content-type': 'application/json; charset=utf-8',
    'content-length': body.length, 'cache-control': 'no-store' });
  res.end(body);
}

function handle(req, res, pathname) {
  const route = pathname.slice(PREFIX.length);
  if (!ROUTES.has(route)) return reply(res, 404, { error: 'unknown PK AI route' });
  const method = route === '/status' ? 'GET' : 'POST';
  if (req.method !== method) return reply(res, 405, { error: method + ' only' });
  let size = 0;
  const chunks = [];
  req.on('data', function (chunk) {
    size += chunk.length;
    if (size <= LIMIT) chunks.push(chunk);
  });
  req.on('error', function () { reply(res, 400, { error: 'PK request interrupted' }); });
  req.on('end', function () {
    if (size > LIMIT) return reply(res, 413, { error: 'PK request too large' });
    const body = Buffer.concat(chunks);
    if (method === 'POST') {
      try { JSON.parse(body.toString('utf8')); }
      catch (e) { return reply(res, 400, { error: 'invalid PK JSON' }); }
    }
    let target;
    try {
      const base = new URL(process.env.MYT_PK_AI_URL || 'http://127.0.0.1:8765');
      if (!/^https?:$/.test(base.protocol)) throw new Error('HTTP(S) required');
      target = new URL(base.href.replace(/\/$/, '') + route);
    } catch (e) { return reply(res, 502, { error: 'invalid MYT_PK_AI_URL' }); }
    const transport = target.protocol === 'https:' ? https : http;
    const upstream = transport.request(target, { method: method,
      headers: { 'content-type': 'application/json', 'content-length': body.length } }, function (response) {
      let received = 0;
      const parts = [];
      response.on('data', function (chunk) {
        received += chunk.length;
        if (received > LIMIT) {
          upstream.destroy();
          reply(res, 502, { error: 'PK AI response too large' });
        } else parts.push(chunk);
      });
      response.on('error', function () { reply(res, 502, { error: 'PK AI response interrupted' }); });
      response.on('end', function () {
        if (received > LIMIT) return;
        try { reply(res, response.statusCode, JSON.parse(Buffer.concat(parts).toString('utf8'))); }
        catch (e) { reply(res, 502, { error: 'invalid PK AI response' }); }
      });
    });
    upstream.setTimeout(4500, function () { upstream.destroy(new Error('timeout')); });
    upstream.on('error', function (error) {
      reply(res, 502, { error: 'PK AI unavailable: ' + error.message });
    });
    res.on('close', function () { if (!res.writableEnded) upstream.destroy(); });
    upstream.end(body);
  });
}

module.exports = { PREFIX: PREFIX, handle: handle };
