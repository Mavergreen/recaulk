let received = false;
on.early = () => { check(received, 'before receive'); end(); };
host.post('emit', [['early']]);
setTimeout(() => { received = true; start(); }, 100);
