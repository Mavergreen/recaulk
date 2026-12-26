// stdout: loaded 0
// stdout: exit: undefined undefined null
// stdout: exiting 0
on.ready = () => {
  process.on('exit', () => {
    const got = [host.post('say', 'posted'), host.call('echo', 1, 99), host.callSync('echo', 1)];
    require('fs').writeSync(1, `exit: ${got.map(String).join(" ")}\n`);
  });
  end();
};
start();
