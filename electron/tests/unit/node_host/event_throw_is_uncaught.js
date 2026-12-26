// Also the order, and that ticks run between two events
const log = [];
process.on('uncaughtException', (error) => log.push(`uncaught ${error.message}`));
receiver.event = (name, payload) => {
  if (name === 'ready') return;
  log.push(`${name} ${JSON.stringify(payload)}`);
  process.nextTick(() => log.push(`tick ${name}`));
  Promise.resolve().then(() => log.push(`promise ${name}`));
  if (name === 'b') throw new Error('from b');
  if (name === 'd') { same(log, ['a 1', 'tick a', 'promise a', 'b undefined', 'uncaught from b', 'tick b', 'promise b',
    'c {"x":null}', 'tick c', 'promise c', 'd []']); end(); }
};
start();
host.post('emit', [['a', 1], ['b'], ['c', {x: null}], ['d', []]]);
