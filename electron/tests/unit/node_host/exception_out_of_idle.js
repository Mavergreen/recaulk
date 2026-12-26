// AppKit catches what Cocoa raises and goes on, and so must the inbox
// stdout: loaded 0
// stdout: before
// stdout: raised and caught
// stdout: after
// stdout: exiting 0
on.before = () => { say('before'); host.post('raiseInIdle'); };
on.raised = () => setTimeout(() => host.post('emit', [['after']]), 20);
on.after = () => { say('after'); end(); };
on.ready = () => host.post('emit', [['before']]);
start();
