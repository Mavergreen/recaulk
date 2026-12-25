const log = [];
process.on('uncaughtException', (error) => log.push(`uncaught ${error.message}`));
receiver.reply = (id, error, value) => {
  log.push([id, error, value]);
  if (id === 5) throw new Error('from 5');
  if (id === 7) { same(log, [[5, null, 'x'], 'uncaught from 5', [6, 'no', undefined], [7, null, null]]); end(); }
};
start();
host.call('echo', 'x', 5);
host.call('fail', 'no', 6);
host.call('check', {ok: true}, 7);
same(log, [], 'no reply inside call');
