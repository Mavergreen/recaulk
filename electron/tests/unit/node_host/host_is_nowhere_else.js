same(Object.keys(host), ['post', 'call', 'callSync', 'receive', 'loaded', 'kept']);
same(host.kept, {}, 'nothing was set aside');
same(globalThis.eval('typeof host'), 'undefined', 'the global scope');
for (const name of Object.getOwnPropertyNames(globalThis)) check(globalThis[name] !== host, name);
same(thrown(() => host.receive()).name, 'TypeError', 'no receiver');
start();
same(thrown(() => host.receive({})).name, 'TypeError', 'a second receiver');
same(settings.three, 3);
const {Worker} = require('worker_threads');
new Worker(`require('worker_threads').parentPort.postMessage([typeof host, typeof settings,
  Object.getOwnPropertyNames(process).filter((name) => /host/i.test(name))])`, {eval: true})
  .on('message', (types) => { same(types, ['undefined', 'undefined', []], 'a worker'); end(); });
