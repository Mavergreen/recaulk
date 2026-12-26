// A timer doesn't end a run of the run loop: without more, ready would wait for a slice of 0.25 s
let from;
on.ready = () => { const took = Date.now() - from; check(took < 180, `${took} ms`); end(); };
host.receive(receiver);
setTimeout(() => { from = Date.now(); host.loaded(); }, 20);
