'use strict';
// Keep the fixture's HTTP and TLS handlers and URL origins, but carry requests
// on Unix sockets in the runner's disposable directory. No DNS or TCP.
const net = require('net');
const os = require('os');
const path = require('path');
// Children (e.g. the switches question) get site URLs but no scratch argument.
const scratch = process.env.STAND_IN_DIR;
const sockets = new Map(JSON.parse(process.env.STAND_IN_SOCKETS));
let next = 20000;
const listen = net.Server.prototype.listen;

// ownAddress() needs a non-loopback origin even on a disconnected host.
os.networkInterfaces = () => ({ fixture: [{ family: 'IPv4', internal: false, address: '192.0.2.1' }] });

net.Server.prototype.listen = function (port, host, ready) {
  if (!Number.isInteger(port) || typeof host !== 'string') throw new Error('unexpected fixture listener');
  if (!port) {
    while (sockets.has(host + ':' + next)) next++;
    port = next++;
  }
  const key = host + ':' + port;
  if (sockets.has(key)) throw new Error('duplicate fixture address ' + key);
  const file = path.join(scratch, process.pid + '-' + sockets.size);
  if (Buffer.byteLength(file) >= 104) throw new Error('fixture socket path too long');
  sockets.set(key, file);
  process.env.STAND_IN_SOCKETS = JSON.stringify([...sockets]);
  this.address = () => ({ address: host, family: 'IPv4', port });
  return listen.call(this, file, ready);
};

exports.socketPath = (url) => {
  // The first-message and mixed-content fixtures use different names for the same IPv4 server.
  // Resolve only the transport. The page must still see the other origin.
  const { host, hostname, port } = new URL(url);
  const loopback = hostname === 'localhost' || hostname === 'localhost.';
  const file = sockets.get(loopback ? '127.0.0.1:' + port : host);
  if (!file) throw new Error('unknown fixture origin ' + url);
  return file;
};
