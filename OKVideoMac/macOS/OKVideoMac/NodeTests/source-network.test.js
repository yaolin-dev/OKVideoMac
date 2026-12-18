'use strict';
const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');
const https = require('node:https');
const { once } = require('node:events');
const { installSourceNetwork } = require('../Resources/NodePatches/source-network.js');
let server, port, restore, requests = [];
before(async () => {
  server = http.createServer(async (req, res) => {
    if (req.url === '/local') { res.end('local'); return; }
    const target = new URL(Buffer.from([0, 1, 2, 3].map(i => req.headers['x-okvideo-target-' + i] || '').join(''), 'base64').toString());
    const options = JSON.parse(Buffer.from(req.headers['x-okvideo-options'], 'base64'));
    let body = ''; for await (const chunk of req) body += chunk;
    requests.push({ target, options, headers: req.headers, body, method: req.method });
    res.setHeader('X-OKVideo-URL', Buffer.from(target.href).toString('base64'));
    res.setHeader('X-OKVideo-Redirects', Buffer.from('[]').toString('base64'));
    if (target.pathname === '/failure') { res.statusCode = 502; res.setHeader('X-OKVideo-Error', 'dns'); res.end(); }
    else if (target.pathname === '/redirect') { res.statusCode = 302; res.setHeader('Location', 'http://next.invalid/echo'); res.end(); }
    else if (target.pathname === '/slow') { req.socket.once('close', () => {}); }
    else if (target.pathname === '/range') { res.statusCode = 206; res.setHeader('Content-Range', 'bytes 2-4/10'); res.end('CDE'); }
    else { res.setHeader('Content-Type', 'application/json'); res.end(JSON.stringify({ body, method: req.method })); }
  });
  server.listen(0, '127.0.0.1'); await once(server, 'listening'); port = server.address().port;
  restore = installSourceNetwork({ endpoint: `http://127.0.0.1:${port}/v1/source-network/12345678-1234-1234-1234-123456789abc` });
});
after(async () => { restore(); server.closeAllConnections(); server.close(); await once(server, 'close'); });
function raw(url, options = {}, body = '') {
  return new Promise((resolve, reject) => {
    const request = (url.startsWith('https:') ? https : http).request(url, options, async response => {
      try { let text = ''; for await (const chunk of response) text += chunk; resolve({ response, text }); } catch (e) { reject(e); }
    });
    request.on('error', reject); request.end(body);
  });
}
test('http and https retain status headers method body and response identity', async () => {
  const first = await raw('https://fixture.invalid/upload', { method: 'POST', headers: { 'Content-Length': '7', Cookie: 'fixture=value' } }, 'payload');
  assert.equal(first.response.statusCode, 200); assert.equal(first.response.url, 'https://fixture.invalid/upload');
  assert.deepEqual(JSON.parse(first.text), { body: 'payload', method: 'POST' });
  assert.equal(requests.at(-1).options.cookies, false); assert.equal(requests.at(-1).headers.cookie, 'fixture=value');
  assert.ok(!Object.keys(first.response.headers).some(k => k.startsWith('x-okvideo-')));
  assert.ok(!first.response.rawHeaders.some(k => String(k).toLowerCase().startsWith('x-okvideo-')));
  const range = await raw('http://fixture.invalid/range', { headers: { Range: 'bytes=2-4' } });
  assert.equal(range.response.statusCode, 206); assert.equal(range.response.headers['content-range'], 'bytes 2-4/10'); assert.equal(range.text, 'CDE');
});
test('fetch passes streaming body and restores final identity', async () => {
  const response = await fetch('https://fixture.invalid/upload', { method: 'POST', body: 'body', headers: { Cookie: 'explicit=only' } });
  assert.equal(response.url, 'https://fixture.invalid/upload'); assert.equal(response.redirected, false);
  const cloned = response.clone(); assert.equal(cloned.url, response.url); assert.equal(cloned.redirected, response.redirected); void cloned.body.cancel();
  assert.deepEqual(await response.json(), { method: 'POST', body: 'body' }); assert.equal(requests.at(-1).options.redirect, 'follow');
  assert.equal(response.headers.get('x-okvideo-url'), null);
});
test('manual redirects preserve the protocol response and error mode rejects', async () => {
  const response = await fetch('http://fixture.invalid/redirect', { redirect: 'manual' });
  assert.equal(response.status, 302); assert.equal(response.headers.get('location'), 'http://next.invalid/echo'); await response.body.cancel();
  await assert.rejects(fetch('http://fixture.invalid/redirect', { redirect: 'error' }), { code: 'ERR_SOURCE_NETWORK_REDIRECT_REJECTED' });
});
test('raw redirect continuation carries only its own routing origin', async () => {
  function follow(url) { return new Promise((resolve, reject) => {
    http.get(url, response => {
      if (response.statusCode === 302) { response.resume(); follow(response.headers.location).then(resolve, reject); }
      else { response.resume(); response.on('end', resolve); }
    }).on('error', reject);
  }); }
  await follow('http://fixture.invalid/redirect'); assert.equal(requests.at(-1).options.proxyChain[0], 'http://fixture.invalid/redirect');
  await raw('http://next.invalid/echo'); assert.equal(requests.at(-1).options.proxyChain, undefined);
});
test('loopback control bypasses the relay', async () => {
  const before = requests.length;
  assert.equal((await raw(`http://127.0.0.1:${port}/local`)).text, 'local');
  assert.equal(await (await fetch(`http://127.0.0.1:${port}/local`)).text(), 'local');
  assert.equal(requests.length, before);
});
test('structured relay failure stays an error and does not become a successful response', async () => {
  await assert.rejects(raw('http://fixture.invalid/failure'), { code: 'ERR_SOURCE_NETWORK_DNS' });
  await assert.rejects(fetch('http://fixture.invalid/failure'), { code: 'ERR_SOURCE_NETWORK_DNS' });
});
test('abort cancels both fetch and raw requests', async () => {
  const controller = new AbortController();
  const request = fetch('http://fixture.invalid/slow', { signal: controller.signal }); setTimeout(() => controller.abort(), 40);
  await assert.rejects(request, { name: 'AbortError' });
  const rawController = new AbortController(); const pending = raw('http://fixture.invalid/slow', { signal: rawController.signal });
  setTimeout(() => rawController.abort(), 40); await assert.rejects(pending, { code: 'ABORT_ERR' });
});
test('custom client TLS requirements cannot be silently discarded', async () => {
  assert.throws(() => https.request('https://fixture.invalid/', { cert: 'fixture' }), { code: 'ERR_SOURCE_NETWORK_UNSUPPORTED_TLS_OPTIONS' });
});

test('cross-origin continuation strips caller-forwarded credentials', async () => {
 await new Promise((resolve, reject) => http.get('http://fixture.invalid/redirect', response => {
   response.resume(); raw(response.headers.location, { headers: { Cookie: 'secret', Authorization: 'secret', Host: 'fixture.invalid' } }).then(resolve,reject);
 }).on('error',reject));
 assert.equal(requests.at(-1).headers.cookie, undefined); assert.equal(requests.at(-1).headers.authorization, undefined);
});
test('upgrades are rejected explicitly and host plus port options normalize correctly', async () => {
 assert.throws(() => http.request('http://fixture.invalid/', { headers: { Upgrade: 'websocket' } }), {code:'ERR_SOURCE_NETWORK_UNSUPPORTED_UPGRADE'});
 await new Promise((resolve,reject) => http.get({host:'fixture.invalid:8080',path:'/echo'}, r => {r.resume();r.on('end',resolve);}).on('error',reject));
 assert.equal(requests.at(-1).target.port, '8080');
});
