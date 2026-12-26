// guest: it may crash; it runs on this 10.9 box only after it has passed in the disposable guest
// repeat: 20
// status: 3
// What quitting an app does: Stop, then End, with everything still going
const {Worker} = require('worker_threads'), crypto = require('crypto'), fs = require('fs');
on.ready = () => {
  process.exitCode = 3;
  for (let i = 0; i < 2; i++) new Worker('let a = []; for (;;) { a.push(new Array(100)); if (a.length > 1e4) a = []; }', {eval: true});
  const read = () => fs.readFile(process.execPath, read);
  const hash = () => crypto.pbkdf2('a', 'b', 20000, 64, 'sha512', hash);
  for (let i = 0; i < 4; i++) { read(); hash(); }
  setTimeout(end, 300);
};
start();
