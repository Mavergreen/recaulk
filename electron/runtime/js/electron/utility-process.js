'use strict';

// utilityProcess. Electron runs these as a child process with a message
// channel to the main process, which is what child_process.fork provides.

const { EventEmitter } = require('events');
const childProcess = require('child_process');
const { askHost } = require('./ask-host');
const { preferencesOf } = require('./creation');

function createUtilityProcess(channel, handlersNow) {
  let last = 0;
  class UtilityProcess extends EventEmitter {
    constructor(modulePath, args = [], options = {}) {
      super();
      // A creation of its own kind, which has no page to have preferences for
      const creation = { kind: 'utility-process', handlers: handlersNow(), ...preferencesOf(undefined).said };
      const processId = ++last;
      const notMade = () => channel.post('process.notMade', { processId });
      try {
        askHost(channel, 'process.accept', { processId, creation });
        this.child = childProcess.fork(modulePath, args || [], {
          env: { ...process.env, ...(options.env || {}) },
          cwd: options.cwd,
          execArgv: options.execArgv || [],
          stdio: options.stdio === 'pipe' ? ['pipe', 'pipe', 'pipe', 'ipc'] : undefined,
          serialization: 'json',
        });
      } catch (error) {
        notMade();             // though the host may have accepted it, too late to answer
        throw error;
      }
      this.pid = this.child.pid;
      this.stdout = this.child.stdout;
      this.stderr = this.child.stderr;
      this.child.on('message', (message) => this.emit('message', message));
      this.child.once('spawn', () => channel.post('process.made', { processId }));
      this.child.once('error', () => { if (this.child.pid === undefined) notMade(); });
      this.child.on('spawn', () => this.emit('spawn'));
      this.child.on('error', (err) => this.emit('error', err));
      this.child.on('exit', (code) => this.emit('exit', code === null ? 0 : code));
      setImmediate(() => this.emit('spawn'));
    }

    postMessage(message) {
      if (this.child.connected) this.child.send(message);
    }

    kill() {
      if (this.child.killed) return false;
      this.child.kill();
      return true;
    }
  }

  return { fork: (modulePath, args, options) => new UtilityProcess(modulePath, args, options) };
}

module.exports = { createUtilityProcess };
