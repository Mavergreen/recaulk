// Every queue Node's own loop would drive, in its order, then what comes from the thread pool, a worker and a child
const log = [];
const {Worker} = require('worker_threads');
on.ready = () => {
  setTimeout(() => log.push('timeout'), 10);
  setImmediate(() => log.push('immediate'));
  Promise.resolve().then(() => log.push('promise'));
  process.nextTick(() => log.push('tick'));
  setTimeout(async () => {
    same(log, ['tick', 'promise', 'immediate', 'timeout']);
    check((await require('fs/promises').readFile('/etc/hosts')).length > 0, 'a file');
    same(await new Promise((done) => new Worker(`require('worker_threads').parentPort.postMessage('hi')`, {eval: true})
      .on('message', done)), 'hi');
    same(await new Promise((done) => require('child_process').spawn('/usr/bin/true').on('exit', done)), 0);
    end();
  }, 50);
};
start();
