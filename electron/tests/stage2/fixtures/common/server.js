'use strict';
// The app's own servers, on this machine only: the pages in pages/, and what the checks ask for.
const fs = require('fs');
const http = require('http');
const https = require('https');
const os = require('os');
const path = require('path');

const PAGES = path.join(__dirname, 'pages');
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8' };
const DOT = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64');

function answer(hits, request, response) {
  const url = new URL(request.url, 'http://x');
  hits.push(url.pathname);
  const send = (type, body, headers = {}) => {
    response.writeHead(200, Object.assign({ 'Content-Type': type, 'Cache-Control': 'no-store' }, headers));
    response.end(body);
  };
  if (url.pathname === '/open') return send('text/plain', 'open', { 'Access-Control-Allow-Origin': '*' });
  if (url.pathname === '/secret') return send('text/plain', 'secret');
  if (url.pathname === '/dot.png') return send('image/png', DOT);
  if (url.pathname === '/insecure.js') return send('text/javascript', 'window.insecureRan = true;');
  const file = path.join(PAGES, path.basename(url.pathname));
  if (!TYPES[path.extname(file)] || !fs.existsSync(file)) {
    response.writeHead(404);
    return response.end();
  }
  const policy = url.searchParams.get('csp');
  return send(TYPES[path.extname(file)], fs.readFileSync(file), policy ? { 'Content-Security-Policy': policy } : {});
}

function listen(server, port, host) {
  return new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(port, host, () => resolve(server.address().port));
  });
}

// {origin, hits, close()}. host is the address to listen on, and the one in the origin.
async function serve({ port = 0, host = '127.0.0.1', secure = null } = {}) {
  const hits = [];
  const handle = (request, response) => answer(hits, request, response);
  const server = secure ? https.createServer(secure, handle) : http.createServer(handle);
  const got = await listen(server, Number(port), host);
  return {
    origin: `${secure ? 'https' : 'http'}://${host}:${got}`, port: got, hits,
    close: () => { server.close(); if (server.closeAllConnections) server.closeAllConnections(); },
  };
}

// platform: http://127.0.0.1 counts as secure, so an https page may load from it. This machine's own address doesn't.
function ownAddress() {
  const all = Object.values(os.networkInterfaces()).reduce((a, b) => a.concat(b), []);
  const one = all.find((a) => !a.internal && (a.family === 'IPv4' || a.family === 4) && !a.address.startsWith('169.254.'));
  if (!one) throw new Error('this machine has no address but the loopback');
  return one.address;
}

module.exports = { serve, ownAddress };
