// A panel or a menu runs the loop in a mode of its own, one of the common modes. The control is a timer that isn't Node's
// stdout: loaded 0
// stdout: in the mode: control many, timers many, files many
// stdout: after it: timers many
// stdout: exiting 0
let timers = 0, files = 0;
const many = (count) => count >= 4 ? 'many' : count <= 1 ? 'none' : `${count}`;
const read = () => require('fs').readFile('/etc/hosts', () => { files++; setTimeout(read, 20); });
on.ready = async () => {
  setInterval(() => timers++, 20);
  read();
  await call('after', 0.1);
  timers = files = 0;
  const control = await call('panelMode', 0.5);
  say(`in the mode: control ${many(control)}, timers ${many(timers)}, files ${many(files)}`);
  timers = 0;
  await call('after', 0.5);
  say(`after it: timers ${many(timers)}`);
  end();
};
start();
