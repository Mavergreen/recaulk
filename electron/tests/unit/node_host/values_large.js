start();
for (const text of ['x'.repeat(8 << 20), '\u4e00'.repeat(8 << 20)]) {
  const from = Date.now();
  check(host.callSync('echo', text) === text, `8 Mi of ${text[0]}`);
  check(host.callSync('echo', {text}).text === text, `8 Mi of ${text[0]}, in an object`);
  console.error(`8 Mi characters, four crossings and JSON twice: ${Date.now() - from} ms`);
}
let deep = 1;
for (let i = 0; i < 5000; i++) deep = [deep];
let got = host.callSync('echo', deep), depth = 0;
while (Array.isArray(got)) { got = got[0]; depth++; }
same([got, depth], [1, 5000], '5000 deep');
end();
