// The host's echo is what JSON.parse(JSON.stringify(x)) gives, and typeOf says what the host itself was handed
start();
const {inspect} = require('util');
const table = [
  [undefined, 'nothing', null], [null, 'null'], [true, 'true'], [false, 'false'], [NaN, 'null'], [Infinity, 'null'],
  [-Infinity, 'null'], [-0, 'integer 0'], [0, 'integer 0'], [1, 'integer 1'], [-7, 'integer -7'], [0.5, 'double 0.5'],
  [2 ** 53, 'integer 9007199254740992'], [2 ** 53 - 1, 'integer 9007199254740991'], [2 ** 62, 'integer 4611686018427387904'],
  [2 ** 63, 'double 9.223372036854776e+18'], [1e300, 'double 1e+300'],
  ['', 'string'], ['a\0b', 'string 61 0 62'], ['caf\u00e9', 'string 63 61 66 e9'], ['\ud83d\ude00', 'string d83d de00'],
  ['a\ud800b', 'string 61 d800 62'], [new Date(0), 'string 31 39 37 30 2d 30 31 2d'],
  [{toJSON: () => 5}, 'integer 5'], [{toJSON: () => undefined}, 'nothing', null], [() => 1, 'nothing', null],
  [Symbol('x'), 'nothing', null], [[], '[]'], [{}, '{}'], [[undefined, , NaN, -0], '[null, null, null, integer 0]'],
  [{a: undefined, b: () => 1, c: null, d: [{}]}, '{c: null, d: [{}]}'], [new Map([[1, 2]]), '{}'],
  [Buffer.from('a'), '{data: [integer 97], type: string 42 75 66 66 65 72}'], [new Number(3), 'integer 3'],
  [{'a\ud800': 1}, '{a\ud800: integer 1}'], [JSON.parse('{"__proto__": {"x": 1}}'), '{__proto__: {x: integer 1}}'],
  ['undefined', 'string 75 6e 64 65 66 69 6e 65'], [{undefined: 'undefined'}, null]];
for (const [value, type, wanted] of table) {
  const json = JSON.stringify(value);
  same(host.callSync('echo', value), json === undefined ? wanted : JSON.parse(json), inspect(value));
  if (type !== null) same(host.callSync('typeOf', value), type, `${inspect(value)}, in the host`);
}
on.give = () => given;
let given;
for (const [value, type] of table) {
  if (type === null) continue;
  given = value;
  same(host.callSync('request', {method: 'give'}).type, type, `${inspect(value)}, as an answer`);
}
same(Object.getPrototypeOf(host.callSync('echo', JSON.parse('{"__proto__": 1}'))), Object.prototype, '__proto__ is a key');
end();
