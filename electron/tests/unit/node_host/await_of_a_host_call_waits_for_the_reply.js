// The reply takes 1 s, in which libuv has nothing alive: only what idle returns says that something is coming
globalThis.hostCall = () => call('after', 1);
const started = Date.now();
on.ready = (loaded) => { same(loaded, 0); check(Date.now() - started >= 990, 'too soon'); end(); };
host.receive(receiver);
import(`${settings.cases}/entries/host-call.mjs`).then(({got}) => { same(got, 'waited'); host.loaded(); });
