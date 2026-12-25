'use strict';
// Channel (channel.js) for an app whose Node runs inside the host's process: the same methods and events, made from the
// host's own functions instead of a socket.
//
// The binding is .superpowers/plans/2026-12-25-electron-stage4.md § 1, "The native binding", and electron/tests/js/
// channel-test.js holds this file to it. host gives post, call and callSync, and calls the receiver's event, reply and
// request. event and reply come only with no JavaScript on the stack; request may come inside callSync.
const { EventEmitter } = require('events');

class NativeChannel extends EventEmitter {
  constructor(host) {
    super();
    this.setMaxListeners(0);
    this.host = host;
    this.nextId = 1;
    this.pending = new Map();
    this.handlers = new Map();
    // What throws here goes back to the host: from event it becomes an uncaught exception, from request the error's text.
    host.receive({
      event: (name, payload) => {
        this.emit('event', name, payload || {});
        this.emit(`event:${name}`, payload || {});
      },
      reply: (id, error, value) => {
        const entry = this.pending.get(id);
        if (!entry) return;
        if (error === null) entry.resolve(value);
        else entry.reject(new Error(error || 'host call failed'));
      },
      request: (method, payload) => {
        const handler = this.handlers.get(method);
        if (!handler) throw new Error(`no node handler for ${method}`);
        return handler(payload || {});
      },
    });
  }

  // Call into the host and await its reply. Rejects with the host's text, or with whatever was thrown for a payload that
  // JSON cannot encode.
  async call(method, payload) {
    const id = this.nextId++;
    const startedAt = Date.now();
    try {
      return await new Promise((resolve, reject) => {
        this.pending.set(id, { resolve, reject });
        this.host.call(method, payload || {}, id);
      });
    } finally {
      this.pending.delete(id);
      this.trace(method, startedAt);
    }
  }

  // Call into the host without awaiting a reply.
  post(method, payload) {
    try { this.host.post(method, payload || {}); }
    catch (err) { this.cannotEncode(method, err); }
    this.trace(method, Date.now());
  }

  // Runs every command sent before it, then this one, and gives its value; null if it failed. A command that has not
  // replied by the time it returns throws EH_LATE_REPLY: our own code must reach it through call. Channel's third
  // argument, a timeout, has no meaning here.
  callSync(method, payload) {
    const startedAt = Date.now();
    try {
      return this.host.callSync(method, payload || {});
    } catch (err) {
      const code = err && err.code;
      if (code === 'EH_LATE_REPLY') throw err;
      if (code === 'EH_HOST_ERROR') console.error(`[main] sync call ${method} failed: ${err.message}`);
      else this.cannotEncode(method, err);
      return null;
    } finally {
      this.trace(method, startedAt);
    }
  }

  // Register a handler the host can call synchronously. It must return a plain value: the host answers a promise with nil.
  handle(method, fn) { this.handlers.set(method, fn); }

  // A payload's own getter or toJSON may throw anything.
  cannotEncode(method, err) {
    console.error(`[main] cannot encode frame for ${method}: ${err instanceof Error ? err.message : String(err)}`);
  }

  // Reports a completed call for anything recording a trace.
  trace(name, startedAt) {
    if (this.listenerCount('trace') === 0) return;
    this.emit('trace', {
      name, category: 'ipc', phase: 'X',
      timestamp: startedAt, duration: Date.now() - startedAt,
    });
  }
}

module.exports = { NativeChannel };
