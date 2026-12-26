'use strict';
// Node end of the host channel. Frames are newline-delimited JSON over the
// inherited socket.
const net = require('net');
const fs = require('fs');
const { EventEmitter } = require('events');
const { StringDecoder } = require('string_decoder');
const switches = require('./switches');

class Channel extends EventEmitter {
  constructor(fd) {
    super();
    this.setMaxListeners(0);
    this.fd = fd;
    this.deferred = [];
    this.socket = new net.Socket({ fd, readable: true, writable: true });
    this.socket.setNoDelay(true);
    this.unfinished = [];     // the text so far of the line whose end hasn't come
    this.lines = [];          // those that have, and that nobody has read yet
    this.nextId = 1;
    this.pending = new Map();
    this.answers = new Map();     // id -> its answer, or null so far: of each callSync that waits, which can be one inside another
    this.handlers = new Map();
    this.socket.on('data', (chunk) => this.onData(chunk));
    this.socket.on('close', () => this.emit('disconnect'));
    this.socket.on('error', (err) => this.emit('disconnect', err));
  }

  // The text of what was read. A character can be cut in two by the end of a read, whoever does the next one.
  textOf(chunk) {
    this.decoder = this.decoder || new StringDecoder('utf8');
    return this.decoder.write(chunk);
  }

  // Looks at what is new only, and joins a line once: a long one comes in thousands of parts.
  take(chunk) {
    const parts = this.textOf(chunk).split('\n');
    const last = parts.pop();
    for (const part of parts) {
      this.unfinished.push(part);
      this.lines.push(this.unfinished.join(''));
      this.unfinished = [];
    }
    if (last) this.unfinished.push(last);
  }

  onData(chunk) {
    this.take(chunk);
    this.routeAll();
  }

  // What has been read. First what callSync read and wasn't its answer: the socket can have more before setImmediate's turn.
  routeAll() {
    try {
      while (this.deferred.length) this.route(this.deferred.shift());
      while (this.lines.length) {
        const line = this.lines.shift();
        if (!line) continue;
        let frame;
        try { frame = JSON.parse(line); } catch (err) { continue; }
        this.route(frame);
      }
    } finally { this.routeSoon(); }     // something is left if a listener of the app's threw
  }

  routeSoon() { if (this.deferred.length || this.lines.length) setImmediate(() => this.routeAll()); }

  route(frame) {
    if (frame.t === 'res') {
      if (this.answers.has(frame.id)) { this.answers.set(frame.id, frame); return; }
      const entry = this.pending.get(frame.id);
      if (!entry) return;
      this.pending.delete(frame.id);
      if (frame.ok) entry.resolve(frame.r);
      else entry.reject(new Error(frame.e || 'host call failed'));
      return;
    }
    if (frame.t === 'evt') {
      this.emit('event', frame.n, frame.p || {});
      this.emit(`event:${frame.n}`, frame.p || {});
      return;
    }
    if (frame.t === 'call') {
      const handler = this.handlers.get(frame.m);
      // refused: the answer is there, and too long. The host tells whoever asked (EHChannel.h callSync:).
      const reply = (ok, value) => {
        try {
          this.write(ok ? { t: 'res', id: frame.id, ok: true, r: value === undefined ? null : value }
                        : { t: 'res', id: frame.id, ok: false, e: String(value) });
        } catch (err) {
          this.write({ t: 'res', id: frame.id, ok: false, refused: true, e: err.message });
        }
      };
      if (!handler) return reply(false, `no node handler for ${frame.m}`);
      try {
        const result = handler(frame.p || {});
        if (result && typeof result.then === 'function') {
          result.then((v) => reply(true, v), (e) => reply(false, e && e.message));
        } else {
          reply(true, result);
        }
      } catch (err) {
        reply(false, err && err.message);
      }
    }
  }

  write(frame) {
    if (switches.debug && (frame.t === 'cmd')) console.error(`[main] -> host ${frame.m}`);
    let encoded;
    try {
      encoded = JSON.stringify(frame);
    } catch (err) {
      console.error(`[main] cannot encode frame for ${frame.m || frame.n || frame.t}: ${err && err.message}`);
      return;
    }
    if (encoded && encoded.length >= this.limit)
      throw new Error(`${frame.m || frame.n || 'the answer'}: the message is too long, ${encoded.length} characters`);
    try { this.socket.write(encoded + '\n'); }
    catch (err) { /* socket closed during shutdown */ }
  }

  // Call into the host and await its reply. waits: the command waits for a person, so the host may not run it while it waits
  // for this process itself (EHChannel.m drainCommands).
  call(method, payload, waits) {
    const id = this.nextId++;
    const startedAt = Date.now();
    return new Promise((resolve, reject) => {
      this.write({ t: 'cmd', id, m: method, p: payload || {}, waits: waits || undefined });
      this.pending.set(id, { resolve, reject });
    }).then((result) => {
      this.trace(method, startedAt);
      return result;
    }, (err) => {
      this.trace(method, startedAt);
      throw err;
    });
  }

  // Call into the host without awaiting a reply. waits: as in call.
  post(method, payload, waits) {
    this.write({ t: 'cmd', m: method, p: payload || {}, waits: waits || undefined });
    this.trace(method, Date.now());
  }

  // Reports a completed call for anything recording a trace.
  trace(name, startedAt) {
    if (this.listenerCount('trace') === 0) return;
    this.emit('trace', {
      name, category: 'ipc', phase: 'X',
      timestamp: startedAt, duration: Date.now() - startedAt,
    });
  }

  // Register a handler the host can call synchronously.
  handle(method, fn) { this.handlers.set(method, fn); }

  // A blocking request to the host. Several Electron APIs — clipboard, screen,
  // systemPreferences, safeStorage — return values synchronously, and cannot be
  // implemented faithfully on top of an async channel. The socket is paused and
  // read directly; frames that arrive meanwhile are replayed afterwards so
  // nothing is lost.
  callSync(method, payload, timeoutMs = 20000) {
    const id = this.nextId++;
    this.write({ t: 'cmd', id, m: method, p: payload || {} });
    this.answers.set(id, null);
    this.socket.pause();
    const chunk = Buffer.alloc(65536);
    const deadline = Date.now() + timeoutMs;
    let answer = null;
    try {
      // Whoever reads puts an answer where the one that waits for it looks: a question's handler may ask the host too
      while (!(answer = this.answers.get(id)) && Date.now() < deadline) {
        let read = 0;
        try {
          read = fs.readSync(this.fd, chunk, 0, chunk.length, null);
        } catch (err) {
          if (err.code === 'EAGAIN') continue;      // nothing ready yet
          if (err.code === 'EOF') break;
          throw err;
        }
        if (read === 0) break;
        this.take(chunk.slice(0, read));
        while (this.lines.length) {
          const line = this.lines.shift();
          if (!line) continue;
          let frame;
          try { frame = JSON.parse(line); } catch (err) { continue; }
          if (frame.t === 'call' || (frame.t === 'res' && this.answers.has(frame.id))) {
            // A call: a request the host is itself blocked on. Deferring it
            // would leave both sides waiting for each other, so it is answered
            // right here.
            this.route(frame);
          } else {
            this.deferred.push(frame);   // handled once the socket resumes
          }
        }
      }
    } finally {
      this.answers.delete(id);
      this.socket.resume();
      this.routeSoon();
    }
    if (!answer) console.error(`[main] sync call ${method} timed out`);
    else if (!answer.ok) console.error(`[main] sync call ${method} failed: ${answer.e}`);
    this.trace(method, deadline - timeoutMs);
    return answer && answer.ok ? answer.r : null;
  }
}

// Of one frame, in characters. A string can be twice as long here, and a page's half of a message can grow on its way.
Channel.prototype.limit = 2 ** 28;

module.exports = { Channel };
