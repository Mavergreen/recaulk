// status: 5
// seconds: 1.9 6
// stdout: loaded 0
// stdout: exiting 5
// open() of a FIFO nobody writes to holds a thread of the pool, which Node's teardown would wait for
on.ready = () => { require('fs').readFile(process.env.EH_FIFO, () => say('read?')); setTimeout(() => process.exit(5), 100); };
start();
