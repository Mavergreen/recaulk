'use strict';
// Preload before the stand-in so even a missing adapter fails before binding or connecting.
const net = require('net');
function localOnly(original, action) {
  return function (...args) {
    const options = Array.isArray(args[0]) ? args[0][0] : args[0];
    const path = typeof options === 'string' ? options : options && options.path;
    if (typeof path !== 'string' || !path.startsWith(process.env.STAND_IN_DIR + '/')) {
      throw new Error('stand-in attempted TCP ' + action);
    }
    // Node passes the URL port alongside socketPath to connect.
    if (typeof options === 'object') delete options.port;
    return original.apply(this, args);
  };
}
net.Server.prototype.listen = localOnly(net.Server.prototype.listen, 'listen');
net.Socket.prototype.connect = localOnly(net.Socket.prototype.connect, 'connect');
