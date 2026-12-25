const log = globalThis.log = [];
on.ready = () => { same(log, ['await', 'awaited', 'loaded']); end(); };
host.receive(receiver);
import(`${settings.cases}/entries/await.mjs`).then(() => { log.push('loaded'); host.loaded(); });
