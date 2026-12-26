// status: 4
// stdout: loaded 0
// stdout: exiting 4
on.ready = () => { process.exitCode = 4; end(); };
start();
