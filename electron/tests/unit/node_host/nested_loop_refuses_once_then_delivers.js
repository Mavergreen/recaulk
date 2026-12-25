// A modal run inside callSync: libuv may not run under JavaScript, must not spin the run loop, and must catch up after
let fired = 0;
on.ready = () => {
  setTimeout(() => fired++, 20);
  require('fs').readFile(process.execPath, () => fired++);
  host.post('emit', [['inside']]);
  const [before, after] = host.callSync('nest', 0.3);
  same(fired, 0, 'fired inside');
  same(after.turns, before.turns, 'turns inside');
  const refused = after.refused - before.refused;
  check(refused >= 1 && refused <= 3, `refused ${refused} times`);
  const wait = setInterval(() => { if (fired === 3) { clearInterval(wait); end(); } }, 10);   // or it never ends, and fails
};
on.inside = () => fired++;
start();
