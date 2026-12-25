'use strict';
// The body of `function (process, require, forks, inspects)`: it runs before any code of the program's, in the main thread
// and in each worker, and require is Node's internal one. forks and inspects: whether those fuses are on. runasnode.cc has
// this file built in, so an update under a running process can't change what its next worker gets.
//
// spec: Electron v44.12.2 lib/node/init.ts -- fork, its message, and helperExecPath

// NODE_OPTIONS in an --env-file, or a node.config.json, can ask for the inspector too, and runasnode.cc sees neither.
if (!inspects && require('inspector').url() !== undefined) {
  process._rawDebug('--inspect is not supported: this app turns the inspector off');
  process.reallyExit(9);
}

// A converted app has no helper programs.
process.helperExecPath = process.execPath;

const childProcess = require('child_process');
const originalFork = childProcess.fork;
childProcess.fork = function fork(modulePath, args, options) {
  if (args === undefined || args === null) {
    args = [];
  } else if (typeof args === 'object' && !Array.isArray(args)) {
    options = args;
    args = [];
  }
  // Node reports what is wrong with these.
  if (typeof modulePath !== 'string' || !Array.isArray(args) ||
      (typeof options !== 'object' && options !== undefined)) {
    return originalFork(modulePath, args, options);
  }
  if (!forks) {
    throw new Error('child_process.fork() is not supported when the runAsNode fuse is disabled; ' +
                    'use utilityProcess.fork() instead');
  }
  // Node takes inherited names from env as well.
  const env = Object.create((options && options.env) || process.env);
  env.ELECTRON_RUN_AS_NODE = '1';
  return originalFork(modulePath, args, { ...options, env });
};
