// seconds: 0 12
on.ready = (loaded) => { same(loaded, 1); end(); };
host.receive(receiver);
import(`${settings.cases}/entries/never.mjs`).then(() => check(false, 'it ended'));
