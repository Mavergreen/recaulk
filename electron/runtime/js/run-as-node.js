'use strict';
// The body of `function (process, require, electron, chrome, resources)`: it runs before any code of the program's, in the
// main thread and in each worker, and require is Node's internal one. The last three are EHRunAsNodeSettings's.
// runasnode.cc has this file built in, so an update under a running process can't change what its next worker gets.
//
// spec: Electron v44.12.2 shell/common/node_bindings.cc, OnNodePreload, and lib/node/init.ts

const readOnly = (object, name, value) =>
  Object.defineProperty(object, name, { value, enumerable: true, configurable: true, writable: false });
readOnly(process, 'resourcesPath', resources);
// A converted app has no helper programs.
readOnly(process, 'helperExecPath', process.execPath);
readOnly(process.versions, 'electron', electron);
if (chrome) readOnly(process.versions, 'chrome', chrome);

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
  // Node takes inherited names from env as well.
  const env = Object.create((options && options.env) || process.env);
  env.ELECTRON_RUN_AS_NODE = '1';
  return originalFork(modulePath, args, { ...options, env });
};

// Code in the app doesn't look for modules outside it.
const path = require('path');
const Module = require('module');
const inside = resources + path.sep;
const originalPaths = Module._nodeModulePaths;
Module._nodeModulePaths = function(from) {
  const paths = originalPaths(from);
  return (path.resolve(from) + path.sep).startsWith(inside) ? paths.filter((p) => p.startsWith(inside)) : paths;
};
