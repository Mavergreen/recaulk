// spec: run_panes.py -- P0's secure page over a TLS version a current WebKit takes, by the Node the upstream suites install.
//       10.9's own Python offers TLS 1.0 at most.
//   usage: node tls.js PAGE PEM ADDRESS STATE    writes STATE/tls, its origin, and serves PAGE until killed
'use strict';
const fs = require('fs');
const https = require('https');
const [page, pem, address, state] = process.argv.slice(2);
const both = fs.readFileSync(pem);
const server = https.createServer({key: both, cert: both}, (request, response) => {
  response.writeHead(200, {'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store'});
  response.end(fs.readFileSync(page));
});
server.listen(0, address, () => {
  fs.writeFileSync(state + '/tls.new', `https://${address}:${server.address().port}`);
  fs.renameSync(state + '/tls.new', state + '/tls');
});
