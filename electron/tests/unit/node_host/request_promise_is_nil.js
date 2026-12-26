// stderr: electron: soon was answered with a promise, which can't wait; the host got nothing
// stderr: electron: fails was answered with a promise, which can't wait; the host got nothing
// stderr: electron: failsLater was answered with a promise, which can't wait; the host got nothing
// The host takes the rejection too, whether it is there already or comes later
process.on('unhandledRejection', (error) => check(false, `unhandled: ${error}`));
on.soon = async () => 1;
on.fails = async () => { throw new Error('at once'); };
on.failsLater = async () => { await null; throw new Error('later'); };
on.ready = () => {
  for (const method of ['soon', 'fails', 'failsLater']) {
    const got = host.callSync('request', {method});
    same([got.status, got.type, got.error], [0, 'nothing', null], method);
  }
  setTimeout(end, 50);
};
start();
