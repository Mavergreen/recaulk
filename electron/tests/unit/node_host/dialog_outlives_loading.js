// A dialog that the host opened from a source of its own while the app loads: the end of loading must not cut it short
// stdout: dialog whole
// stdout: loaded 0
// stdout: exiting 0
on.ready = end;
host.receive(receiver);
host.post('dialogSoon');
setTimeout(() => { setInterval(() => {}, 20); host.loaded(); }, 100);
