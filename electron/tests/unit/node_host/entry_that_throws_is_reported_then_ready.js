const log = [];
on.ready = (loaded) => { same(log, ['from the entry']); same(loaded, 0); end(); };
host.receive(receiver);
import(`${settings.cases}/entries/throws.mjs`).catch((error) => { log.push(error.message); host.loaded(); });
