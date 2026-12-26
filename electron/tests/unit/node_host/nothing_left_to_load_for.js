// Neither loaded nor waiting for anything
// stdout: loaded 1
// stdout: exiting 0
// seconds: 0 12
on.ready = (loaded) => { same(loaded, 1); end(); };
host.receive(receiver);
