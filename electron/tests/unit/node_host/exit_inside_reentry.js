// status: 7
// stdout: loaded 0
// stdout: exit 7
// stdout: exiting 7
on.leave = () => { process.on('exit', (code) => require('fs').writeSync(1, `exit ${code}\n`)); process.exit(7); };
on.ready = () => { host.callSync('request', {method: 'leave'}); say('still here'); };
start();
