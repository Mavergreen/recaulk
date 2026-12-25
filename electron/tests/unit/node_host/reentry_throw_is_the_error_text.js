// message of an Error, String() of anything else, and never nothing
process.on('uncaughtException', (error) => check(false, `uncaught: ${error}`));
class Own extends Error {}
const things = {error: new RangeError('out of it'), own: new Own('its own'), dom: new DOMException('a DOM one'),
  foreign: require('vm').runInNewContext(`new Error('from elsewhere')`), text: 'only text', number: 5, nothing: undefined,
  symbol: Symbol('s'), object: {message: 'not an Error'}, empty: new Error(''), blank: '',
  getter: Object.defineProperty(new Error(), 'message', {get() { throw new Error('again'); }}),
  bare: Object.create(null)};
on.throws = (what) => { throw things[what]; };
on.cycle = () => { const loop = {}; loop.loop = loop; return loop; };
start();
const ask = (method, payload) => host.callSync('request', {method, payload});
const got = ask('throws', 'error');
same([got.status, got.error, got.type], [-1, 'out of it', 'nothing']);
for (const [what, text] of Object.entries({own: 'its own', dom: 'a DOM one', foreign: 'from elsewhere', text: 'only text',
  number: '5', nothing: 'undefined', symbol: 'Symbol(s)', object: '[object Object]', empty: 'host call failed',
  blank: 'host call failed', getter: 'host call failed', bare: 'host call failed'}))
  same(ask('throws', what).error, text, what);
check(ask('cycle').error.includes('circular'), 'a cycle for an answer');
setImmediate(end);
