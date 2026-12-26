// status: 1
// stdout: loaded 0
// stdout: exiting 1
// stderr: Error: nobody catches this
on.ready = () => { throw new Error('nobody catches this'); };
start();
