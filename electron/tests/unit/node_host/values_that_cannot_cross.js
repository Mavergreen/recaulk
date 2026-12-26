// Nothing is sent. V8's own refusals are TypeErrors, and what a getter or toJSON throws comes through as it was
start();
const loop = {name: 'loop'};
loop.loop = loop;
const own = new SyntaxError('its own');
const sends = (value) => [() => host.post('end', value), () => host.call('end', value, 1), () => host.callSync('end', value)];
for (const [value, text] of [[loop, 'circular'], [1n, 'BigInt'], [{x: 1n}, 'BigInt']]) for (const send of sends(value)) {
  const error = thrown(send);
  same(error.name, 'TypeError', text);
  check(String(error.message).includes(text), error.message);
}
for (const value of [{toJSON() { throw own; }}, {get x() { throw own; }}])
  for (const send of sends(value)) check(thrown(send) === own, 'the very error');
same(thrown(() => host.post('end', {toJSON() { throw 'text'; }})), 'text');
setTimeout(() => { on.over = end; host.post('emit', [['over']]); }, 50);
