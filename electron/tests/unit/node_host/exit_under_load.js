// guest: it may crash; it runs on this 10.9 box only after it has passed in the disposable guest
// repeat: 20
// status: 3
const {Worker} = require('worker_threads'), crypto = require('crypto'), fs = require('fs');
on.ready = () => {
  for (let i = 0; i < 2; i++) new Worker('let a = []; for (;;) { a.push(new Array(100)); if (a.length > 1e4) a = []; }', {eval: true});
  const read = () => fs.readFile(process.execPath, read);
  const hash = () => crypto.pbkdf2('a', 'b', 20000, 64, 'sha512', hash);
  for (let i = 0; i < 4; i++) { read(); hash(); }
  let junk = [];
  setInterval(() => { for (let i = 0; i < 1e4; i++) junk.push({i}); if (junk.length > 1e5) junk = []; }, 1);
  setTimeout(() => process.exit(3), 300);
};
start();
