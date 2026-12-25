// A tick or promise of the inner entry would otherwise run in the middle of the outer one's work
const log = [];
on.inner = () => {
  process.nextTick(() => log.push('tick'));
  Promise.resolve().then(() => log.push('promise'));
  log.push('inner');
};
on.ready = () => {
  host.callSync('request', {method: 'inner'});
  log.push('outer');
  same(log, ['inner', 'outer'], 'before the outer entry ends');
  setImmediate(() => { same(log, ['inner', 'outer', 'tick', 'promise'], 'after'); end(); });
};
start();
