'use strict';
// A server for loads that take their time, which also hears what a page says without the app: a request for /said/TEXT.
const http = require('http');

async function slow() {
  const said = [];
  const server = http.createServer((request, response) => {
    const { pathname } = new URL(request.url, 'http://x');
    const page = (body, headers = {}) => {
      response.writeHead(200, { 'Content-Type': 'text/html', 'Cache-Control': 'no-store', ...headers });
      response.end(`<!doctype html><title>${pathname}</title><body>${body}</body>`);
    };
    if (pathname.startsWith('/said/')) {
      said.push(decodeURIComponent(pathname.slice(6)));
      response.writeHead(204);
      response.end();
    } else if (pathname === '/slow') {
      setTimeout(() => page('slow'), 1200);
    } else if (pathname === '/unfinished') {
      page('<img src="/never">');      // the document is there, and its load isn't done
    } else if (pathname === '/never') {
      // no answer
    } else if (pathname === '/isolated') {
      page('isolated', { 'Cross-Origin-Opener-Policy': 'same-origin', 'Cross-Origin-Embedder-Policy': 'require-corp' });
    } else if (pathname === '/missing') {
      response.writeHead(404);
      response.end();
    } else {
      page('quick');
    }
  });
  await new Promise((resolve, reject) => { server.once('error', reject); server.listen(0, '127.0.0.1', resolve); });
  return { origin: `http://127.0.0.1:${server.address().port}`, said };
}

module.exports = { slow };
