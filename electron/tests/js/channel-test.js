'use strict';
// spec: .superpowers/plans/2026-12-25-electron-stage4.md § 1, "The native binding" -- NativeChannel is today's Channel to
//       its callers. One table of cases runs against both: channel.js with a fake peer on its socket, native-channel.js
//       with a fake host. A case whose two logs may differ says so, and only the binding's own table admits one.
const assert = require('assert');
const fs = require('fs');
const path = require('path');

const JS = path.resolve(__dirname, '../../runtime/js');
const { Channel } = require(path.join(JS, 'channel.js'));
const { NativeChannel } = require(path.join(JS, 'native-channel.js'));

delete process.env.EH_DEBUG;   // channel.js logs its frames under it

const turn = () => new Promise((resolve) => setImmediate(resolve));
async function settle() { for (let i = 0; i < 12; i++) await turn(); }
const text = (value) => (value === undefined ? 'undefined' : JSON.stringify(value));

// What a command does in the host: gives a value, fails with a text, or returns before it has an answer.
class HostError extends Error {}
const LATE = Symbol('late');

// A world is one app on one channel, and the host at its other end. Everything either side sees goes into its log, in
// order. commands maps a method to what the host does with it; it may call event() and request() on the world meanwhile.
class World {
  constructor(commands) {
    this.commands = commands || {};
    this.log = [];
  }

  say(line) { this.log.push(line); }

  runCommand(method, payload) {
    this.say(`host ${method} ${text(payload)}`);
    const command = this.commands[method];
    return command ? command(payload, this) : null;
  }

  // Delivers one thing with no JavaScript under it, as node::CallbackScope does: a throw is an uncaught exception.
  deliver(fn) {
    try { fn(); } catch (err) { this.say(`uncaught ${err.message}`); }
  }
}

// channel.js, whose peer runs the frames in order when it gets to them, or when callSync waits for it.
class OldWorld extends World {
  constructor(commands) {
    super(commands);
    this.sent = [];
    this.lines = [];
    this.asked = new Map();
    this.fd = -7;   // no file has it; fs.readSync is ours for it
    const channel = this.channel = Object.create(Channel.prototype);
    Object.assign(channel, { fd: this.fd, buffer: '', nextId: 1, pending: new Map(), handlers: new Map(), deferred: [] });
    channel.socket = {
      write: (line) => {
        const frame = JSON.parse(line);
        if (frame.t === 'res') this.asked.get(frame.id)(frame);
        else { this.sent.push(frame); this.later(); }
      },
      pause: () => { this.paused = true; },
      resume: () => { this.paused = false; this.later(); },
    };
  }

  later() { setImmediate(() => { if (!this.paused) { this.work(); this.pump(); } }); }

  work() {
    while (this.sent.length) {
      const { id, m, p } = this.sent.shift();
      let answer;
      try {
        const value = this.runCommand(m, p);
        answer = { t: 'res', id, ok: true, r: value === undefined ? null : value };   // as EHChannel.m does
      }
      catch (err) {
        if (!(err instanceof HostError)) throw err;
        answer = { t: 'res', id, ok: false, e: err.message };
      }
      if (id !== undefined) this.lines.push(answer);
    }
  }

  pump() {
    if (this.paused || !this.lines.length) return;
    const line = this.lines.shift();
    this.deliver(() => this.channel.onData(Buffer.from(JSON.stringify(line) + '\n')));
    this.later();
  }

  readSync(chunk) {
    this.work();
    assert(this.lines.length, 'callSync waits for a peer that has nothing to say');
    return chunk.write(JSON.stringify(this.lines.shift()) + '\n');
  }

  event(name, payload) { this.lines.push({ t: 'evt', n: name, p: payload }); this.later(); }

  reply(id, value) { this.lines.push({ t: 'res', id, ok: true, r: value }); this.later(); }

  // The host's own wait: the answer comes through said().
  request(method, payload) {
    const id = `h${this.asked.size}`;
    this.asked.set(id, (frame) => this.say(frame.ok ? `answer ${text(frame.r)}` : `answer error ${frame.e}`));
    if (this.paused) this.lines.push({ t: 'call', id, m: method, p: payload });
    else this.deliver(() => this.channel.route({ t: 'call', id, m: method, p: payload }));
  }
}
const readSync = fs.readSync;
let oldWorld = null;
fs.readSync = function (fd, chunk) {
  return oldWorld && fd === oldWorld.fd ? oldWorld.readSync(chunk) : readSync.apply(this, arguments);
};

// The binding, as § 1 writes it.
class NewWorld extends World {
  constructor(commands) {
    super(commands);
    this.outbox = [];
    this.inbox = [];
    this.ids = [];
    this.received = 0;
    // What a getter or a toJSON throws comes through as it is, and what JSON leaves out is nil.
    const encode = (payload) => {
      const encoded = JSON.stringify(payload);
      return encoded === undefined ? undefined : JSON.parse(encoded);
    };
    const nilIsNull = (value) => (value === undefined ? null : value);
    const queue = (method, payload, id) => {
      const encoded = encode(payload);
      if (this.exited) return;
      this.outbox.push({ method, payload: encoded, id });
      this.later();
    };
    this.nilIsNull = nilIsNull;
    this.host = {
      post: (method, payload, ...rest) => { assert.strictEqual(rest.length, 0); queue(method, payload); },
      call: (method, payload, id) => { this.ids.push(id); queue(method, payload, id); },
      callSync: (method, payload, ...rest) => {
        assert.strictEqual(rest.length, 0);
        const encoded = encode(payload);
        if (this.exited) return null;
        this.work();
        let value;
        try { value = this.runCommand(method, encoded); }
        catch (err) {
          throw err instanceof HostError ? Object.assign(new Error(err.message), { code: 'EH_HOST_ERROR' }) : err;
        }
        if (value === LATE) throw Object.assign(new Error(`${method} has not replied`), { code: 'EH_LATE_REPLY' });
        return nilIsNull(encode(value));
      },
      receive: (receiver) => { this.received++; this.receiver = receiver; },
      loaded: () => { throw new Error('loaded is the bootstrap\'s to call'); },
    };
    this.channel = new NativeChannel(this.host);
  }

  later() { setImmediate(() => { this.work(); this.pump(); }); }

  work() {
    while (this.outbox.length) {
      const { method, payload, id } = this.outbox.shift();
      let reply;
      try { reply = [id, null, this.nilIsNull(this.runCommand(method, payload))]; }
      catch (err) {
        if (!(err instanceof HostError)) throw err;
        reply = [id, err.message, undefined];
      }
      if (id !== undefined) this.inbox.push(['reply', ...reply]);
    }
  }

  // The receiver's functions are called with no receiver of their own: the host keeps only the three functions.
  pump() {
    if (!this.inbox.length) return;
    const [name, ...args] = this.inbox.shift();
    const fn = this.receiver[name];
    this.deliver(() => fn(...args));
    this.later();
  }

  event(name, payload) { this.inbox.push(['event', name, payload]); this.later(); }

  reply(id, value) { this.inbox.push(['reply', id, null, value]); this.later(); }

  request(method, payload) {
    const { request } = this.receiver;
    let value;
    try { value = request(method, payload); }
    catch (err) { this.say(`answer error ${(err instanceof Error ? err.message : String(err)) || 'host call failed'}`); return; }
    if (value && typeof value.then === 'function') {
      this.say(`host was given a promise by ${method}`);
      value.then(null, () => {});
      value = null;
    }
    this.say(`answer ${text(value === undefined ? null : value)}`);
  }
}

const cycle = () => { const o = {}; o.self = o; return o; };
const CYCLE = (() => { try { return JSON.stringify(cycle()); } catch (err) { return err.message; } })();
const throwing = (thrown) => ({ toJSON() { throw thrown; } });
const boom = (message) => () => { throw new Error(message); };
const fails = (message) => () => { throw new HostError(message); };

// name: [commands, what the app does with (channel, world), the log]. The log is one list, or { old, now }.
const CASES = {
  'post, post, callSync reach the host in that order': [{ c: () => 3 }, (channel, world) => {
    channel.post('a', { n: 1 });
    channel.post('b');
    world.say(`got ${text(channel.callSync('c', { n: 3 }))}`);
  }, ['host a {"n":1}', 'host b {}', 'host c {"n":3}', 'got 3']],

  'nothing is run or answered before post and call return': [{ b: () => 2 }, (channel, world) => {
    channel.post('a');
    channel.call('b').then((value) => world.say(`got ${value}`));
    world.say('returned');
  }, ['returned', 'host a {}', 'host b {}', 'got 2']],

  'a call sent before a callSync is run first and answered after': [{ a: () => 1, b: () => 2 }, (channel, world) => {
    channel.call('a', { x: 1 }).then((value) => world.say(`call ${value}`));
    world.say(`callSync ${channel.callSync('b')}`);
  }, ['host a {"x":1}', 'host b {}', 'callSync 2', 'call 1']],

  'calls are answered each with its own value': [{ add: ({ n }) => n + 1 }, (channel, world) => {
    for (const n of [1, 2, 3]) channel.call('add', { n }).then((value) => world.say(`${n} ${value}`));
  }, ['host add {"n":1}', 'host add {"n":2}', '1 2', 'host add {"n":3}', '2 3', '3 4'].sort()],

  'an event reaches both names, in order, with {} for no payload': [{}, (channel, world) => {
    channel.on('event:x', (payload) => world.say(`event:x ${text(payload)}`));
    channel.on('event', (name, payload) => world.say(`event ${name} ${text(payload)}`));
    world.event('x', { n: 1 });
    world.event('y', { n: 2 });
    world.event('x');
    world.event('x', null);
  }, ['event x {"n":1}', 'event:x {"n":1}', 'event y {"n":2}', 'event x {}', 'event:x {}', 'event x {}', 'event:x {}']],

  'events during a callSync come after it, in order': [{ c: (payload, world) => {
    world.event('one');
    world.event('two');
    return 'c';
  } }, (channel, world) => {
    channel.on('event', (name) => world.say(`event ${name}`));
    world.say(`got ${channel.callSync('c')}`);
    world.say(`got ${channel.callSync('d')}`);
  }, ['host c {}', 'got c', 'host d {}', 'got null', 'event one', 'event two']],

  'a listener that throws is uncaught, and the next event still comes': [{}, (channel, world) => {
    channel.on('event', (name) => { world.say(`event ${name}`); if (name === 'bad') throw new Error('first'); });
    channel.on('event:bad', () => world.say('event:bad'));
    channel.on('event:worse', boom('second'));
    for (const name of ['bad', 'worse', 'good']) world.event(name);
  }, ['event bad', 'uncaught first', 'event worse', 'uncaught second', 'event good']],

  'a listener that throws does not lose a reply': [{ a: (payload, world) => { world.event('bad'); return 1; } }, (channel, world) => {
    channel.on('event:bad', boom('thrown'));
    channel.call('a').then((value) => world.say(`got ${value}`));
  }, ['host a {}', 'uncaught thrown', 'got 1']],

  'a request is answered with what its handler returns': [{}, (channel, world) => {
    channel.handle('m', (payload) => ({ was: payload }));
    channel.handle('nothing', () => {});
    channel.handle('no', () => false);
    world.request('m', { n: 1 });
    world.request('m');
    world.request('nothing', {});
    world.request('no', {});
    channel.handle('m', () => 'the newer handler');
    world.request('m', {});
  }, ['answer {"was":{"n":1}}', 'answer {"was":{}}', 'answer null', 'answer false', 'answer "the newer handler"']],

  'a request with no handler, and one whose handler throws': [{}, (channel, world) => {
    channel.handle('bad', boom('broken'));
    world.request('window.none', {});
    world.request('bad', {});
    channel.handle('ok', () => 1);
    world.request('ok', {});
  }, ['answer error no node handler for window.none', 'answer error broken', 'answer 1']],

  'a request inside a callSync is answered before it returns': [{ 'window.close': (payload, world) => {
    world.request('window.openRequest', { url: 'u' });
    return 'closed';
  } }, (channel, world) => {
    channel.handle('window.openRequest', ({ url }) => { world.say(`asked ${url}`); return { action: 'deny' }; });
    world.say(`got ${channel.callSync('window.close')}`);
  }, ['host window.close {}', 'asked u', 'answer {"action":"deny"}', 'got closed']],

  // the binding: a promise returned from request is logged and answered with nil, by the host
  'a handler that returns a promise': [{}, (channel, world) => {
    channel.handle('m', () => Promise.resolve(5));
    world.request('m', {});
    world.say('returned');
  }, { old: ['returned', 'answer 5'], now: ['host was given a promise by m', 'answer null', 'returned'] }],

  'a host error in callSync is logged and gives null': [{ bad: fails('no such window') }, (channel, world) => {
    world.say(`got ${channel.callSync('bad')}`);
    world.say(`got ${channel.callSync('fine')}`);
  }, ['host bad {}', 'stderr [main] sync call bad failed: no such window', 'got null', 'host fine {}', 'got null']],

  'a host error in call rejects with its text': [{ bad: fails('no such window'), blank: fails('') }, (channel, world) => {
    for (const method of ['bad', 'blank']) {
      channel.call(method).then(() => world.say('resolved'), (err) => world.say(`${method} ${err.constructor.name} ${err.message}`));
    }
  }, ['host bad {}', 'host blank {}', 'bad Error no such window', 'blank Error host call failed']],

  'a host error in post is nobody\'s': [{ bad: fails('x') }, (channel) => {
    channel.post('bad');
    channel.post('next');
  }, ['host bad {}', 'host next {}']],

  'a post that JSON cannot encode is logged, and the next is sent': [{}, (channel, world) => {
    channel.post('bad', cycle());
    world.say('returned');
    channel.post('good');
  }, [`stderr [main] cannot encode frame for bad: ${CYCLE}`, 'returned', 'host good {}']],

  'a post whose payload throws is logged, whatever it throws': [{}, (channel, world) => {
    for (const thrown of [new Error('mine'), new RangeError('range')]) channel.post('bad', throwing(thrown));
    world.say('returned');
    channel.post('good');
  }, ['stderr [main] cannot encode frame for bad: mine', 'stderr [main] cannot encode frame for bad: range', 'returned', 'host good {}']],

  // today's Channel says "undefined" for a string, and "null" for null
  'a post whose payload throws what is not an Error': [{}, (channel) => {
    channel.post('bad', throwing('text'));
    channel.post('bad', throwing(null));
    channel.post('good');
  }, { old: ['stderr [main] cannot encode frame for bad: undefined', 'stderr [main] cannot encode frame for bad: null', 'host good {}'],
    now: ['stderr [main] cannot encode frame for bad: text', 'stderr [main] cannot encode frame for bad: null', 'host good {}'] }],

  'a payload that JSON leaves out is sent as nil': [{ a: () => 1 }, async (channel, world) => {
    channel.post('a', () => {});
    channel.post('a', { toJSON() {} });
    world.say(`callSync ${channel.callSync('a', () => {})}`);
    world.say(`call ${await channel.call('a', () => {})}`);
  }, ['host a undefined', 'host a undefined', 'host a undefined', 'callSync 1', 'host a undefined', 'call 1']],

  'a command that gives nothing gives null': [{ a: () => undefined }, async (channel, world) => {
    world.say(`${channel.callSync('a')} ${await channel.call('a')}`);
  }, ['host a {}', 'host a {}', 'null null']],

  'payloads and values have JSON\'s reductions': [{ echo: (payload) => payload }, async (channel, world) => {
    const payload = { a: undefined, b: NaN, c: [undefined, , -0], d: new Date(0), e: { toJSON: () => 'json' } };
    world.say(text(channel.callSync('echo', payload)));
    world.say(text(await channel.call('echo', payload)));
  }, (() => {
    const reduced = '{"b":null,"c":[null,null,0],"d":"1970-01-01T00:00:00.000Z","e":"json"}';
    return [`host echo ${reduced}`, reduced, `host echo ${reduced}`, reduced];
  })()],

  'falsy payloads are {}, and falsy values stay what they are': [{ zero: () => 0, no: () => false, blank: () => '' }, async (channel, world) => {
    for (const method of ['zero', 'no', 'blank']) {
      world.say(text(channel.callSync(method, null)));
      world.say(text(await channel.call(method, 0)));
    }
    channel.post('zero', '');
  }, ['host zero {}', '0', 'host zero {}', '0', 'host no {}', 'false', 'host no {}', 'false',
    'host blank {}', '""', 'host blank {}', '""', 'host zero {}']],

  'a reply that nobody waits for is dropped': [{ a: () => 1 }, async (channel, world) => {
    channel.on('event', (name) => world.say(`event ${name}`));
    world.reply(99, 'x');
    await channel.call('a');
    world.reply(1, 'again');
    world.event('after');
  }, ['host a {}', 'event after']],

  'every kind of command is traced': [{ bad: fails('x') }, async (channel, world) => {
    channel.post('untraced');
    channel.on('trace', (entry) => {
      const { timestamp, duration, ...rest } = entry;
      assert(Math.abs(Date.now() - timestamp) < 5000 && duration >= 0 && duration < 5000, text(entry));
      world.say(`trace ${text(rest)}`);
    });
    const traced = (name) => `trace {"name":"${name}","category":"ipc","phase":"X"}`;
    channel.post('p');
    channel.callSync('s');
    await channel.call('c');
    await channel.call('bad').catch(() => {});
    channel.callSync('bad');
    assert.strictEqual(world.log.filter((line) => line === traced('bad')).length, 2);
  }, ['trace {"name":"p","category":"ipc","phase":"X"}', 'host untraced {}', 'host p {}', 'host s {}',
    'trace {"name":"s","category":"ipc","phase":"X"}', 'host c {}', 'trace {"name":"c","category":"ipc","phase":"X"}',
    'host bad {}', 'trace {"name":"bad","category":"ipc","phase":"X"}', 'host bad {}',
    'stderr [main] sync call bad failed: x', 'trace {"name":"bad","category":"ipc","phase":"X"}']],
};
// Which of several commands and replies comes first is the host's business; only this case has both under way.
const UNORDERED = new Set(['calls are answered each with its own value']);

async function run(world, app) {
  const { error } = console;
  console.error = (...args) => world.say(`stderr ${args.join(' ')}`);
  try {
    await app(world.channel, world);
    await settle();
  } finally { console.error = error; }
  return world.log;
}

const tests = {};
for (const [name, [commands, app, expected]] of Object.entries(CASES)) {
  for (const [which, Made] of [['old', OldWorld], ['now', NewWorld]]) {
    tests[`${which}: ${name}`] = async () => {
      const world = new Made(commands);
      oldWorld = which === 'old' ? world : null;
      const log = await run(world, app);
      assert.deepStrictEqual(UNORDERED.has(name) ? [...log].sort() : log, expected[which] || expected);
    };
  }
}

// NativeChannel alone, by what the binding says and today's Channel never had.
const alone = (name, commands, app) => {
  tests[`now: ${name}`] = async () => { const world = new NewWorld(commands); await run(world, app); };
};

alone('EH_LATE_REPLY is thrown on, and not logged', { late: () => LATE, fine: () => 1 }, async (channel, world) => {
  const traced = [];
  channel.on('trace', (entry) => traced.push(entry.name));
  assert.throws(() => channel.callSync('late'), { code: 'EH_LATE_REPLY', message: 'late has not replied' });
  assert.deepStrictEqual(world.log, ['host late {}']);
  assert.deepStrictEqual(traced, ['late']);
  assert.strictEqual(channel.callSync('fine'), 1);
  assert.strictEqual(await channel.call('fine'), 1);
});

alone('commands before a late one still ran, in order', { late: () => LATE }, (channel, world) => {
  channel.post('a');
  assert.throws(() => channel.callSync('late'), { code: 'EH_LATE_REPLY' });
  channel.post('b');
  assert.strictEqual(channel.callSync('c'), null);
  assert.deepStrictEqual(world.log, ['host a {}', 'host late {}', 'host b {}', 'host c {}']);
});

alone('callSync gives null at once for a payload that JSON cannot encode', {}, (channel, world) => {
  assert.strictEqual(channel.callSync('bad', cycle()), null);
  assert.deepStrictEqual(world.log, [`stderr [main] cannot encode frame for bad: ${CYCLE}`]);
});

alone('call rejects for a payload that JSON cannot encode, and forgets it', { a: () => 1 }, async (channel, world) => {
  await assert.rejects(channel.call('bad', cycle()), (err) => err instanceof TypeError && err.message === CYCLE);
  assert.strictEqual(channel.pending.size, 0);
  assert.deepStrictEqual(world.log, []);
  assert.strictEqual(await channel.call('a'), 1);
  assert.strictEqual(channel.pending.size, 0);
});

alone('whatever a payload throws, callSync logs it and call rejects with it', {}, async (channel, world) => {
  const mine = Object.assign(new Error('mine'), { code: 'ITS_OWN' });
  for (const [thrown, said] of [[mine, 'mine'], ['text', 'text'], [null, 'null'], [undefined, 'undefined']]) {
    assert.strictEqual(channel.callSync('bad', throwing(thrown)), null);
    assert.strictEqual(world.log.pop(), `stderr [main] cannot encode frame for bad: ${said}`);
    let rejected = 'nothing';
    await channel.call('bad', throwing(thrown)).catch((err) => { rejected = err; });
    assert.strictEqual(rejected, thrown);
  }
  assert.deepStrictEqual([world.log, channel.pending.size], [[], 0]);
});

alone('a callSync that cannot be encoded leaves the outbox alone', {}, async (channel, world) => {
  channel.post('a');
  assert.strictEqual(channel.callSync('bad', cycle()), null);
  assert.deepStrictEqual(world.log, [`stderr [main] cannot encode frame for bad: ${CYCLE}`]);
  await settle();
  assert.strictEqual(world.log[1], 'host a {}');
});

alone('nothing is made for a trace that nobody listens to', {}, (channel) => {
  const emitted = [];
  channel.emit = (name) => emitted.push(name);
  channel.post('a');
  channel.callSync('b');
  assert.deepStrictEqual(emitted, []);
});

alone('the timeout means nothing', { slow: () => { const end = Date.now() + 30; while (Date.now() < end); return 1; } }, (channel) => {
  assert.strictEqual(channel.callSync('slow', {}, 1), 1);   // the fake host refuses a third argument
});

alone('ids are whole numbers from 1, never used twice', { bad: fails('x') }, async (channel, world) => {
  for (const method of ['a', 'bad', 'c']) await channel.call(method).catch(() => {});
  await channel.call('d', cycle()).catch(() => {});
  channel.callSync('e');
  await channel.call('f');
  assert.deepStrictEqual(world.ids, [1, 2, 3, 4, 5]);
});

alone('it is received once, by its constructor, with the three functions', {}, (channel, world) => {
  assert.strictEqual(world.received, 1);
  assert.deepStrictEqual(Object.keys(world.receiver).sort(), ['event', 'reply', 'request']);
});

alone('the promise a handler returned is the host\'s to see', {}, (channel, world) => {
  const promise = Promise.resolve(1);
  channel.handle('m', () => promise);
  assert.strictEqual(world.receiver.request('m', {}), promise);
});

alone('any number of listeners is no leak', {}, (channel) => assert.strictEqual(channel.getMaxListeners(), 0));

alone('event returns nothing', {}, (channel, world) => {
  channel.on('event', () => 5);
  assert.strictEqual(world.receiver.event('x', {}), undefined);
});

alone('disconnect never comes, not at the end either', { late: () => LATE }, async (channel, world) => {
  channel.on('disconnect', () => world.say('disconnect'));
  world.event('x');
  assert.throws(() => channel.callSync('late'), { code: 'EH_LATE_REPLY' });
  channel.post('a');
  await settle();
  world.exited = true;
  channel.post('b');
  channel.call('c').then(() => world.say('settled'), () => world.say('settled'));
  assert.strictEqual(channel.callSync('d'), null);
  await settle();
  assert.deepStrictEqual(world.log, ['host late {}', 'host a {}']);
});

process.exitCode = 1;   // until every test has ended: a promise that never settles would let node leave with 0
(async () => {
  let failed = 0;
  const names = Object.keys(tests);
  for (const name of names) {
    try { await tests[name](); console.log(`ok ${name}`); }
    catch (err) { failed++; console.log(`FAIL ${name}: ${err.message}`); }
  }
  console.log(`${names.length - failed} of ${names.length} passed`);
  process.exitCode = failed ? 1 : 0;
})();
