// An entry that is no wakeup of libuv's schedules a timer and a connection: nothing but the pump after it sees them
const net = require('net');
on.after = () => {
  const start = Date.now();
  setTimeout(() => {
    const took = Date.now() - start;
    check(took < 1000, `${took} ms for 50`);
    const server = net.createServer((socket) => socket.end()).listen(0, '127.0.0.1', () =>
      net.connect(server.address().port, '127.0.0.1', function() { this.destroy(); server.close(end); }));
  }, 50);
};
start();
host.post('emitAfter', 0.4);
