'use strict';
const { EventEmitter } = require('events');
const path = require('path');
const fs = require('fs');
const compat = require('../compat');
const { askUse } = require('./ask-host');
const { lets } = require('./listeners');

function ensureDir(dir) {
  try { fs.mkdirSync(dir, { recursive: true }); } catch (err) { /* best effort */ }
  return dir;
}

function createApp(ctx) {
  const app = new EventEmitter();
  app.setMaxListeners(0);

  const overrides = Object.create(null);
  let aboutPanelOptions = {};
  let dockBadge = '';
  let dockMenu = null;
  const switches = new Map();
  // The system locale changes rarely, so it is fetched once and kept.
  let cachedLocale = null;
  const localeInfo = () => {
    if (!cachedLocale) {
      const info = ctx.channel.callSync('app.getLocale', {}) || {};
      cachedLocale = {
        locale: info.locale || 'en-US',
        countryCode: info.countryCode || 'US',
      };
    }
    return cachedLocale;
  };
  const commandLineArguments = [];
  // An app may rely on a switch for its safety, so one that gets no such switch doesn't go on without it. The host ends too.
  const endUnlessAccepted = (what, said) => {
    try { askUse(ctx.channel, what, said); }
    catch (error) {
      console.error(`[main] ${error.message}; the app ends`);
      process.exit(1);
      throw error;         // the app has another process.exit. The host ends it all the same (EHApp.m endBecause:)
    }
  };
  let appPath = ctx.appPath;
  let name = ctx.appName;
  let readyResolved = false;
  let readyResolve;
  const readyPromise = new Promise((resolve) => { readyResolve = resolve; });

  ctx.channel.on('event:app.ready', () => {
    if (readyResolved) return;
    readyResolved = true;
    readyResolve();
    app.emit('ready', {}, {});
  });

  // spec: Electron 28.3.3 and 44.12.2 (run 52016099374, endings): before-quit, each window's close and closed, will-quit, quit. Any of
  //       them but the last can call it off, and so can a page. Read in v28.3.3's browser.cc and window_list.cc: the last window
  //       comes first, and the others are still asked once one has refused.
  let quitting = false, asking = false, ending = false;      // ending: will-quit is asked, or was the last to be
  let asked = new Set();                    // the windows that this quit waits for
  const openWindows = () => [...ctx.windows.values()].filter((window) => !window.isView);
  const stay = () => {
    quitting = false;
    ctx.channel.post('app.stays', {});      // the system may be waiting to hear (EHApp.m applicationShouldTerminate:)
  };
  const end = () => {
    if (ending) return;
    ending = true;
    ctx.finishDestroyed();
    if (!lets(app, 'will-quit')) { ending = false; stay(); return; }
    lets(app, 'quit', 0);
    ctx.channel.post('app.quit', {});
  };
  const quit = () => {
    if (quitting || asking) return;
    asking = true;
    quitting = lets(app, 'before-quit');
    asking = false;
    if (!quitting) { stay(); return; }
    const open = openWindows().reverse();
    asked = new Set(open);
    if (!open.length) end();
    for (const window of open) window.close();
  };
  ctx.windowStays = () => { if (quitting) stay(); };
  ctx.channel.on('event:app.beforeQuit', quit);        // a person or the system asks for it
  // spec: the same run and case: the last window has closed, not for a quit, and an app that doesn't listen quits. How, is read in both
  //       releases' lib/browser/init.ts: by a listener of Electron's own, so removeAllListeners keeps the app running.
  app.on('window-all-closed', () => { if (app.listenerCount('window-all-closed') === 1) quit(); });
  // A window that was made meanwhile isn't asked by this quit, as in Electron. There the quit then stays under way until that window
  // closes, and a later one does nothing (read in both releases' browser.cc); here it is over, since the system may be waiting.
  ctx.windowClosed = (window) => {
    asked.delete(window);
    if (ending) return;
    const open = openWindows().length > 0;
    if (!open && quitting) end();
    else if (!open) lets(app, 'window-all-closed');
    else if (quitting && !asked.size) stay();
  };
  // Electron delivers custom-scheme launches through open-url; apps use it to
  // complete a browser-based sign-in handoff.
  ctx.channel.on('event:app.openUrl', ({ url }) => {
    const event = { preventDefault: () => {} };
    app.emit('open-url', event, url);
  });

  Object.assign(app, {
    whenReady: () => readyPromise,
    isReady: () => readyResolved,
    quit,
    exit: (code = 0) => { ctx.channel.post('app.quit', {}); process.exit(code); },
    // Starts the bundle again once this process has gone; the app still has
    // to quit itself, as it does anywhere else.
    relaunch: () => ctx.channel.post('app.relaunch', {}),
    focus: () => ctx.channel.post('app.focus', {}),
    hide: () => ctx.channel.post('app.hide', {}),
    getName: () => name,
    setName: (value) => { name = value; },
    getVersion: () => ctx.appVersion,
    getAppPath: () => appPath,
    setAppPath: (value) => { appPath = value; },
    // Electron creates these on demand; apps assume the directory exists.
    getPath: (which) => {
      if (overrides[which]) return ensureDir(overrides[which]);
      const managed = {
        userData: path.join(ctx.userDataRoot, name),
        sessionData: path.join(ctx.userDataRoot, name),
        logs: path.join(ctx.userDataRoot, name, 'logs'),
        crashDumps: path.join(ctx.userDataRoot, name, 'crashes'),
      };
      if (managed[which]) return ensureDir(managed[which]);
      const known = ctx.paths[which];
      if (known) return known;
      compat.record('app.getPath', which);
      return ensureDir(path.join(ctx.userDataRoot, name));
    },
    setPath: (which, value) => {
      if (typeof which !== 'string' || typeof value !== 'string') {
        throw new TypeError('setPath requires a name and a path');
      }
      overrides[which] = value;
    },
    // Apps call this before configuring their logger; throwing here leaves the
    // logger with no transports and the app silently undiagnosable.
    setAppLogsPath: (value) => {
      overrides.logs = value || path.join(ctx.userDataRoot, name, 'logs');
      ensureDir(overrides.logs);
    },
    userAgentFallback: ctx.userAgent,
    getLocale: () => localeInfo().locale,
    getSystemLocale: () => localeInfo().locale,
    getLocaleCountryCode: () => localeInfo().countryCode,
    getPreferredSystemLanguages: () => [localeInfo().locale],
    getSystemVersion: () => process.getSystemVersion(),
    isAccessibilitySupportEnabled: () =>
      !!(ctx.channel.callSync('app.getAccessibility', {}) || {}).enabled,
    // The setting belongs to the system, so an app asking for it has nothing
    // of its own to turn on.
    setAccessibilitySupportEnabled: () => {},
    isPackaged: true,
    // A converted app is a single process, so the lock is always available.
    requestSingleInstanceLock: () => true,
    hasSingleInstanceLock: () => true,
    releaseSingleInstanceLock: () => {},
    setAsDefaultProtocolClient: (scheme) => {
      ctx.channel.post('app.setAsDefaultProtocolClient', { scheme: String(scheme) });
      return true;
    },
    isDefaultProtocolClient: (scheme) =>
      !!ctx.channel.callSync('app.isDefaultProtocolClient', { scheme: String(scheme) }),
    removeAsDefaultProtocolClient: () => true,
    getApplicationNameForProtocol: (url) =>
      ctx.channel.callSync('app.getApplicationNameForProtocol', { url: String(url) }) || '',
    getApplicationInfoForProtocol: (url) => Promise.resolve({
      name: ctx.channel.callSync('app.getApplicationNameForProtocol', { url: String(url) }) || '',
      icon: null, path: '',
    }),
    getLoginItemSettings: () =>
      ctx.channel.callSync('app.getLoginItemSettings', {}) ||
      { openAtLogin: false, openAsHidden: false, wasOpenedAtLogin: false,
        wasOpenedAsHidden: false, restoreState: false, executableWillLaunchAtLogin: false, launchItems: [] },
    setLoginItemSettings: (settings = {}) =>
      ctx.channel.callSync('app.setLoginItemSettings', { openAtLogin: !!settings.openAtLogin }),
    addRecentDocument: (path) =>
      ctx.channel.post('app.recentDocuments', { what: 'add', path: String(path) }),
    clearRecentDocuments: () => ctx.channel.post('app.recentDocuments', { what: 'clear' }),
    setUserTasks: () => true,          // Windows-only in Electron
    setJumpList: () => 'ok',           // Windows-only in Electron
    setAboutPanelOptions: (options) => { aboutPanelOptions = options || {}; },
    showAboutPanel: () => ctx.channel.post('app.showAboutPanel', {}),
    getFileIcon: (path) => {
      const result = ctx.channel.callSync('app.getFileIcon', { path: String(path) }) || {};
      return Promise.resolve(ctx.nativeImage.createFromBuffer(
        result.png ? Buffer.from(result.png, 'base64') : Buffer.alloc(0)));
    },
    // These describe a Chromium process model this runtime does not have, so
    // they report on the processes that do exist.
    getGPUFeatureStatus: () => ({
      '2d_canvas': 'enabled', gpu_compositing: 'enabled', webgl: 'enabled',
    }),
    getGPUInfo: () => Promise.resolve({ auxAttributes: {}, gpuDevice: [] }),
    getAppMetrics: () => [{
      pid: process.pid, type: 'Browser',
      cpu: { percentCPUUsage: 0, idleWakeupsPerSecond: 0 },
      memory: { workingSetSize: Math.round(process.memoryUsage().rss / 1024) },
    }],
    // The host has it for the windows that come after; nothing else of it exists here
    enableSandbox: () => { askUse(ctx.channel, 'use', { name: 'enable_sandbox' }); },
    disableHardwareAcceleration: () => {},   // no Chromium compositor to disable
    disableDomainBlockingFor3DAPIs: () => {},
    setActivationPolicy: (policy) =>
      ctx.channel.post('app.setActivationPolicy', { policy: String(policy) }),
    show: () => ctx.channel.post('app.show', {}),
    isHidden: () => !!ctx.channel.callSync('app.isHidden', {}),
    // Chromium switches have no engine to configure here, but the accessor
    // contract is real: what is appended can be read back and removed.
    commandLine: {
      appendSwitch: (name, value) => {
        const said = { name: String(name), value: value === undefined ? undefined : String(value) };
        endUnlessAccepted('switch', said);
        switches.set(said.name, said.value || '');
      },
      removeSwitch: (name) => { switches.delete(String(name)); },
      hasSwitch: (name) => switches.has(String(name)),
      getSwitchValue: (name) => switches.get(String(name)) || '',
      appendArgument: (value) => {
        const said = { value: String(value) };
        endUnlessAccepted('argument', said);
        commandLineArguments.push(said.value);
      },
      getArguments: () => [...commandLineArguments],
    },
    dock: {
      setBadge: (text) => { dockBadge = String(text || '');
        ctx.channel.post('app.setBadge', { text: dockBadge }); },
      getBadge: () => dockBadge,
      bounce: (type) =>
        ctx.channel.callSync('app.dock', { what: 'bounce', critical: type === 'critical' }) || 0,
      cancelBounce: (requestId) => ctx.channel.post('app.dock', { what: 'cancelBounce', requestId }),
      downloadFinished: (path) => ctx.channel.post('shell.bounceDownload', { path: String(path) }),
      setIcon: (image) => ctx.channel.post('app.dock',
        { what: 'setIcon', path: typeof image === 'string' ? image : (image && image.getPath ? image.getPath() : '') }),
      setMenu: (menu) => { dockMenu = menu;
        ctx.channel.post('app.dock', { what: 'setMenu', template: ctx.serializeMenu(menu) }); },
      getMenu: () => dockMenu,
      show: () => { ctx.channel.post('app.dock', { what: 'show' }); return Promise.resolve(); },
      hide: () => ctx.channel.post('app.dock', { what: 'hide' }),
      isVisible: () => !!ctx.channel.callSync('app.dock', { what: 'isVisible' }),
    },
  });

  return app;
}

module.exports = { createApp };
