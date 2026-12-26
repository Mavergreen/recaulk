'use strict';
// A server for loads that take their time, which also hears what a page says without the app: a request for /said/TEXT.
// `waiting` has the paths that were asked for and have no answer yet; `meanwhile` has it as it was at each /said.
const http = require('http');

async function slow() {
  const said = [];
  const waiting = new Set();
  const meanwhile = {};
  const server = http.createServer((request, response) => {
    const { pathname } = new URL(request.url, 'http://x');
    const page = (body, headers = {}) => {
      response.writeHead(200, { 'Content-Type': 'text/html', 'Cache-Control': 'no-store', ...headers });
      response.end(`<!doctype html><title>${pathname}</title><body>${body}</body>`);
    };
    if (pathname.startsWith('/said/')) {
      said.push(decodeURIComponent(pathname.slice(6)));
      meanwhile[said[said.length - 1]] = [...waiting];
      response.writeHead(204);
      response.end();
    } else if (pathname === '/owed') {
      response.end([...waiting].join());
    } else if (pathname === '/slow') {
      waiting.add(pathname);
      setTimeout(() => { waiting.delete(pathname); page('slow'); }, 1200);
    } else if (pathname === '/unfinished') {
      page('<img src="/never">');      // the document is there, and its load isn't done
    } else if (pathname === '/never') {
      waiting.add(pathname);           // for good
    } else if (pathname === '/file') {
      // Two halves, so that a download can be stopped between them.
      const half = Buffer.alloc(100000, 'a');
      response.writeHead(200, { 'Content-Type': 'application/octet-stream', 'Content-Length': 2 * half.length, ETag: '"one"',
        'Accept-Ranges': 'bytes', 'Content-Disposition': 'attachment; filename="kept.bin"' });
      response.write(half);
      setTimeout(() => response.end(half), 500);
    } else if (pathname === '/isolated') {
      page('isolated', { 'Cross-Origin-Opener-Policy': 'same-origin', 'Cross-Origin-Embedder-Policy': 'require-corp' });
    } else if (pathname === '/moves') {
      page(`<script>location = ${JSON.stringify(new URL(request.url, 'http://x').searchParams.get('to'))}</script><p>and more</p>`);
    } else if (pathname === '/missing') {
      response.writeHead(404);
      response.end();
    } else {
      page('quick');
    }
  });
  await new Promise((resolve, reject) => { server.once('error', reject); server.listen(0, '127.0.0.1', resolve); });
  return { origin: `http://127.0.0.1:${server.address().port}`, said, waiting, meanwhile };
}

module.exports = { slow };
