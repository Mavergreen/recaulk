// A run loop under JavaScript, itself under uv_run. In this host the guard keeps libuv from being entered again, so nothing
// is counted; node-host.sh runs the same case in a host without the guard
// stdout: loaded 0
// stdout: refused some, nested none
// stdout: exiting 0
on.ready = () => setTimeout(() => {
  require('fs').readFile('/etc/hosts', () => {});   // it wakes the descriptor, which is still armed
  const [before, after] = host.callSync('nest', 0.1);
  const some = (name) => after[name] > before[name] ? 'some' : 'none';
  say(`refused ${some('refused')}, nested ${some('nested')}`);
  end();
}, 10);
start();
