// The compilation leaves libuv empty, so what awaits it runs in the drain of V8's tasks. A dialog opened there has a
// wakeup refused, and the timer after it must still come
const leb = (n) => { const bytes = []; do { bytes.push(n & 127 | (n > 127 ? 128 : 0)); n >>= 7; } while (n); return bytes; };
const section = (id, bytes) => Buffer.concat([Buffer.from([id, ...leb(bytes.length)]), bytes]);
const count = 3000, body = Buffer.concat([Buffer.from([0]), Buffer.alloc(3000, Buffer.from([0x41, 1, 0x1a])), Buffer.from([0x0b])]);
const wasm = Buffer.concat([Buffer.from([0, 97, 115, 109, 1, 0, 0, 0]),   // enough functions that it takes a while
  section(1, Buffer.from([1, 0x60, 0, 0])), section(3, Buffer.from([...leb(count), ...Array(count).fill(0)])),
  section(10, Buffer.concat([Buffer.from(leb(count)), ...Array(count).fill(Buffer.concat([Buffer.from(leb(body.length)), body]))]))]);
on.ready = (loaded) => { same(loaded, 0); end(); };
host.receive(receiver);
WebAssembly.compile(wasm).then(async () => {
  const [before, after] = host.callSync('nestAwake', 0.1);
  check(after.refused > before.refused, 'no wakeup was refused, so this shows nothing');
  same(after.turns, turns, 'turns before, so that it ran in the drain');
  const from = Date.now();
  await new Promise((resolve) => setTimeout(resolve, 20));
  check(Date.now() - from < 2000, `${Date.now() - from} ms for 20`);
  host.loaded();
});
const turns = 1;
