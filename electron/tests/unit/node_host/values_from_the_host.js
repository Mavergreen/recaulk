// stderr: can't cross to JavaScript, and became null
start();
const got = host.callSync('made'), nested = [[1, {}], '', JSON.parse('{"__proto__": 1}')];
same(got, {nan: null, infinity: null, minusZero: 0, yes: true, no: false, null: null, lone: 'a\ud800b', big: 2 ** 53,
  half: 0.5, int: -7, unsigned: 2 ** 64, date: null, data: null, latin: 'caf\u00e9', nested, astral: '\u{1f600}',
  zero: 'a\0b'});
check(Object.is(got.minusZero, 0), '-0 as 0');
end();
