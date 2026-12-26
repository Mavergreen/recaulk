const check = (ok, text) => host.post('check', {ok: !!ok, text: String(text)});
const same = (got, want, text = 'value') => check(require('util').isDeepStrictEqual(got, want),
  `${text}: got ${require('util').inspect(got)}, not ${require('util').inspect(want)}`);
const thrown = (work) => { try { work(); } catch (error) { return error; } return {name: 'nothing thrown'}; };
const say = (text) => host.post('say', String(text));
const end = () => host.post('end');
const on = {}, waiting = new Map();
let ids = 0;
const receiver = {
  event(name, payload) { on[name]?.(payload); },
  reply(id, error, value) { const settle = waiting.get(id); waiting.delete(id); settle(error, value); },
  request(method, payload) { return on[method](payload); }};
const call = (method, payload) => new Promise((resolve, reject) => {
  waiting.set(++ids, (error, value) => error === null ? resolve(value) : reject(new Error(error)));
  host.call(method, payload, ids); });
const start = () => { host.receive(receiver); host.loaded(); };
