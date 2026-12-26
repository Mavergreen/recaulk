// A dialog run from the inbox, once in the run loop's callout for libuv's timer and once in that for its descriptor.
// CFRunLoop doesn't fire a timer whose callout is on the stack
// stdout: loaded 0
// stdout: from a timer
// stdout: a timer
// stdout: a file
// stdout: modal over
// stdout: from a file
// stdout: a timer
// stdout: a file
// stdout: modal over
// stdout: exiting 0
const {readFile} = require('fs');
const modal = (then) => {
  setTimeout(() => { say('a timer'); readFile('/etc/hosts', () => say('a file')); }, 50);
  call('modalFromIdle').then(then);
};
on.ready = () => setTimeout(() => {
  say('from a timer');
  modal(() => readFile('/etc/hosts', () => { say('from a file'); modal(end); }));
}, 20);
start();
