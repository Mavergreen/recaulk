const log = globalThis.log = [];
on.ready = (loaded) => { same(log, ['module', 'loaded']); same(loaded, 0); end(); };
host.receive(receiver);
import(`${settings.cases}/entries/module.mjs`).then(({name}) => { same(name, 'module'); log.push('loaded'); host.loaded(); });
