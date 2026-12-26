'use strict';
// A server whose pages leave, stay, or bring a cookie. It hears what a page says without the app, at /said/TEXT; `asked` has
// the paths that it owes for good, and `owed` what it was asked for by the time of each /said.
const http = require('http');

// Each owes one thing that never comes, but for the first.
const OWES = { nothing: '', image: '<img src="/never">', script: '<script src="/never"></script>',
  'async script': '<script async src="/never"></script>', frame: '<iframe src="/never"></iframe>',
  'an XHR': `<script>var x = new XMLHttpRequest(); x.open('GET', '/never'); x.send();</script>`, 'a script\'s image': `<script>new Image().src = '/never';</script>` };

async function site() {
  const said = [];
  const asked = new Set();
  const owed = {};
  const server = http.createServer((request, response) => {
    const { pathname, searchParams } = new URL(request.url, 'http://x');
    const page = (body, headers = {}) => {
      response.writeHead(200, { 'Content-Type': 'text/html', 'Cache-Control': 'no-store', ...headers });
      response.end(`<!doctype html><title>${pathname}</title><body>${body}</body>`);
    };
    if (pathname.startsWith('/said/')) {
      const text = decodeURIComponent(pathname.slice(6));
      said.push(text);
      owed[text] = [...asked];
      response.writeHead(204);
      response.end();
    } else if (pathname === '/never') {
      asked.add(pathname);
    } else if (pathname === '/owes') {
      const go = `navigator.sendBeacon('/said/moves'); location.href = ${JSON.stringify(searchParams.get('to'))};`;
      const ms = Number(searchParams.get('ms'));
      const script = `<script>${ms ? `setTimeout(() => { ${go} }, ${ms});` : go}</script>`;
      const what = OWES[searchParams.get('what')];
      if (searchParams.has('stays')) { page(what); return; }
      // What stops the parser would keep a script after it from running.
      page(ms ? script + what : what + script);
    } else if (pathname === '/framed') {
      page('<iframe src="/quick?frame"></iframe>');
    } else if (pathname === '/cookies') {
      const set = searchParams.getAll('set');
      page('cookies', set.length ? { 'Set-Cookie': set } : {});
    } else {
      page('quick');
    }
  });
  await new Promise((resolve, reject) => { server.once('error', reject); server.listen(0, '127.0.0.1', resolve); });
  return { origin: `http://127.0.0.1:${server.address().port}`, said, owed };
}

module.exports = { site };
