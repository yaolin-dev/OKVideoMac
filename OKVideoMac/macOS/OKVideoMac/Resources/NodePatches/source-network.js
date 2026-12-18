'use strict';
// Scoped HTTP transport for the existing Node runtime. No global cookie store,
// proxy environment, TLS trust override, or source-specific behavior.
const http = require('node:http');
const https = require('node:https');
const { urlToHttpOptions } = require('node:url');
const { AsyncLocalStorage } = require('node:async_hooks');
const { syncBuiltinESMExports } = require('node:module');
const installed = Symbol.for('okvideo.source-network.transport');

function installSourceNetwork({ endpoint }) {
  if (globalThis[installed]) throw new Error('Source network transport already installed');
  const relay = new URL(endpoint);
  if (relay.protocol !== 'http:' || relay.hostname !== '127.0.0.1' || relay.username || relay.password ||
      !/^\/v1\/source-network\/[a-f0-9-]{36}$/i.test(relay.pathname) || relay.search || relay.hash) {
    throw new Error('Invalid source network capability');
  }
  const originalHTTP = http.request;
  const originalHTTPS = https.request;
  const originalHTTPGet = http.get;
  const originalHTTPSGet = https.get;
  const originalFetch = globalThis.fetch;
  const redirectScope = new AsyncLocalStorage();
  const direct = Buffer.from(JSON.stringify({ version: 1, enabled: false })).toString('base64');
  const local = host => {
    const value = String(host).toLowerCase().replace(/^\[|\]$/g, '').replace(/\.$/, '');
    return value === 'localhost' || value === '::1' || value === '0:0:0:0:0:0:0:1' || /^127\./.test(value) || /^::ffff:127\./.test(value);
  };
  const failure = code => Object.assign(new Error('Source network request failed (' + code + ')'), { code: 'ERR_SOURCE_NETWORK_' + String(code).toUpperCase() });
  const internal = name => String(name).toLowerCase().startsWith('x-okvideo-');
  function metadata(target, mode, timeout, proxyChain) {
    const encoded = Buffer.from(target.href).toString('base64');
    if (encoded.length > 16000) throw failure('url_limit');
    const headers = {};
    for (let offset = 0; offset < encoded.length; offset += 4000) headers['X-OKVideo-Target-' + offset / 4000] = encoded.slice(offset, offset + 4000);
    headers['X-OKVideo-Options'] = Buffer.from(JSON.stringify({
      redirect: mode, maximumRedirects: 20, timeout: Math.max(0.001, Math.min(3600, timeout || 30)),
      cookies: false, fallbackProxy: direct, ...(proxyChain?.length ? { proxyChain } : {})
    })).toString('base64');
    return headers;
  }
  function request(protocol, original, ...args) {
    let [input, extra, callback] = args;
    if (typeof extra === 'function') { callback = extra; extra = undefined; }
    let options;
    if (typeof input === 'string' || input instanceof URL) options = { ...urlToHttpOptions(new URL(input)), ...(extra || {}) };
    else options = { ...(input || {}) };
    const hostname = options.hostname || options.host || 'localhost';
    const authority = String(hostname).includes(':') && !String(hostname).startsWith('[') && !/^[^:]+:\d+$/.test(String(hostname)) ? '[' + hostname + ']' : hostname;
    const target = new URL(options.path || '/', (options.protocol || protocol) + '//' + authority + (options.port ? ':' + options.port : ''));
    if (local(target.hostname) || options.socketPath) return original.apply(protocol === 'https:' ? https : http, args);
    if (!['http:', 'https:'].includes(target.protocol) || String(options.method || 'GET').toUpperCase() === 'CONNECT') throw failure('unsupported_protocol');
    // A custom TLS identity must never be silently dropped by the relay.
    if (options.ca || options.cert || options.key || options.pfx || options.rejectUnauthorized === false || options.checkServerIdentity || options.servername || options.secureProtocol) throw failure('unsupported_tls_options');
    let raw = options.headers || {};
    if (Array.isArray(raw)) {
      const mapped = {}; for (let i = 0; i < raw.length; i += 2) mapped[raw[i]] = raw[i + 1]; raw = mapped;
    }
    const headers = {};
    for (const [name, value] of Object.entries(raw)) if (!internal(name) && !['proxy-authorization', 'proxy-connection'].includes(name.toLowerCase())) headers[name] = value;
    if (options.auth && !Object.keys(headers).some(name => name.toLowerCase() === 'authorization')) headers.Authorization = 'Basic ' + Buffer.from(options.auth).toString('base64');
    target.username = ''; target.password = ''; target.hash = '';
    let chain = [];
    const parent = redirectScope.getStore();
    if (parent && !parent.used && parent.target === target.href && Date.now() - parent.created < 60000) {
      parent.used = true; chain = parent.chain;
      if (chain.length > 20) throw failure('redirect_limit');
      if (new URL(chain.at(-1)).origin !== target.origin) for (const name of Object.keys(headers)) {
        if (['authorization', 'cookie', 'host'].includes(name.toLowerCase())) delete headers[name];
      }
    }
    if (Object.keys(headers).some(name => name.toLowerCase() === 'upgrade')) throw failure('unsupported_upgrade');
    Object.assign(headers, metadata(target, 'manual', options.timeout ? options.timeout / 1000 : 30, chain));
    // Use a real ClientRequest to retain write/backpressure, abort, timeout,
    // socket and IncomingMessage semantics used by HTTP libraries.
    const upstream = originalHTTP.call(http, {
      protocol: 'http:', hostname: relay.hostname, port: relay.port, path: relay.pathname,
      method: options.method || 'GET', headers, agent: false,
      ...(options.signal ? { signal: options.signal } : {}),
      ...(options.timeout ? { timeout: options.timeout } : {}),
      ...(options.maxHeaderSize ? { maxHeaderSize: options.maxHeaderSize } : {})
    });
    const emit = upstream.emit;
    upstream.emit = function(event, ...values) {
      if (event !== 'response') return emit.call(this, event, ...values);
      const response = values[0], error = response.headers['x-okvideo-error'];
      if (error) { response.resume(); queueMicrotask(() => upstream.destroy(failure(error))); return true; }
      const encodedURL = response.headers['x-okvideo-url'];
      const finalURL = encodedURL ? Buffer.from(encodedURL, 'base64').toString() : target.href;
      for (const name of Object.keys(response.headers)) if (internal(name)) delete response.headers[name];
      response.rawHeaders = response.rawHeaders.filter((_, index, list) => !internal(list[index - index % 2]));
      response.url = finalURL;
      const location = response.headers.location;
      if ([300, 301, 302, 303, 307, 308].includes(response.statusCode) && location) {
        let next; try { next = new URL(location, target).href; } catch (_) { return emit.call(this, event, ...values); }
        return redirectScope.run({ target: next, chain: [...chain, target.href], created: Date.now(), used: false }, () => emit.call(this, event, ...values));
      }
      return emit.call(this, event, ...values);
    };
    if (typeof callback === 'function') upstream.once('response', callback);
    return upstream;
  }
  http.request = function(...args) { return request('http:', originalHTTP, ...args); };
  https.request = function(...args) { return request('https:', originalHTTPS, ...args); };
  http.get = function(...args) { const value = http.request(...args); value.end(); return value; };
  https.get = function(...args) { const value = https.request(...args); value.end(); return value; };
  if (typeof originalFetch === 'function') globalThis.fetch = async function(input, init) {
    const original = new Request(input, init);
    const target = new URL(original.url);
    if (local(target.hostname) || !['http:', 'https:'].includes(target.protocol)) return originalFetch(input, init);
    const headers = new Headers(original.headers);
    for (const key of [...headers.keys()]) if (internal(key) || key === 'proxy-authorization' || key === 'host') headers.delete(key);
    const mode = original.redirect === 'follow' ? 'follow' : 'manual';
    for (const [name, value] of Object.entries(metadata(target, mode, 30))) headers.set(name, value);
    const response = await originalFetch(relay, { method: original.method, headers, body: original.body,
      signal: original.signal, redirect: 'manual', ...(original.body ? { duplex: 'half' } : {}) });
    const error = response.headers.get('x-okvideo-error');
    if (error) { await response.body?.cancel(); throw failure(error); }
    if (original.redirect === 'error' && response.status >= 300 && response.status < 400 && response.headers.has('location')) {
      await response.body?.cancel(); throw failure('redirect_rejected');
    }
    const finalURL = response.headers.get('x-okvideo-url');
    const hops = response.headers.get('x-okvideo-redirects');
    const clean = new Headers(response.headers);
    for (const name of [...clean.keys()]) if (internal(name)) clean.delete(name);
    const output = new Response(response.body, { status: response.status, statusText: response.statusText, headers: clean });
    function identify(value) {
      const clone = value.clone.bind(value);
      Object.defineProperties(value, { type: { value: response.type }, clone: { value: () => identify(clone()) }, url: { value: finalURL ? Buffer.from(finalURL, 'base64').toString() : target.href },
      redirected: { value: hops ? JSON.parse(Buffer.from(hops, 'base64').toString()).length > 0 : false } });
    return value;
    }
    return identify(output);
  };
  globalThis[installed] = true;
  syncBuiltinESMExports();
  return () => {
    http.request = originalHTTP; https.request = originalHTTPS; http.get = originalHTTPGet; https.get = originalHTTPSGet;
    globalThis.fetch = originalFetch; delete globalThis[installed]; syncBuiltinESMExports();
  };
}
module.exports = { installSourceNetwork };
