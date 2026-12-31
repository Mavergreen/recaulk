'use strict';
// Assembles the object returned by require('electron') in the main process.
const { EventEmitter } = require('events');
const { randomUUID } = require('crypto');
const path = require('path');
const os = require('os');
const codec = require('../codec');
const compat = require('../compat');
const switches = require('../switches');
const { askUse } = require('./ask-host');
const { isText } = require('./carry');
const { preferencesOf } = require('./creation');
const { asUncaught } = require('./listeners');
const { createApp } = require('./app');
const { createBrowserWindow } = require('./browser-window');
const { createNet } = require('./net');
const { createNativeImage } = require('./native-image');
const { createWebRequests } = require('./web-request');
const { MessageChannelMain, MessagePortMain } = require('./message-channel');
const { createUtilityProcess } = require('./utility-process');
const { TouchBar } = require('./touch-bar');

function build(channel, env) {
  // The user agent an Electron build of this app would have presented, which
  // the host also sets on every web view it creates.
  const ctx = {
    channel,
    // The host sets this with an engine that says which document each message is from (EHEngine.h EHFrameRef attributed). Such
    // an engine also takes and gives values as clone.js's text.
    attributed: !!env.attributed,
    userAgent: env.userAgent || '',
    appPath: env.appPath,
    appName: env.appName,
    appVersion: env.appVersion,
    userDataRoot: path.join(os.homedir(), 'Library', 'Application Support'),
    paths: {
      home: os.homedir(),
      appData: path.join(os.homedir(), 'Library', 'Application Support'),
      temp: os.tmpdir(),
      desktop: path.join(os.homedir(), 'Desktop'),
      documents: path.join(os.homedir(), 'Documents'),
      downloads: path.join(os.homedir(), 'Downloads'),
      music: path.join(os.homedir(), 'Music'),
      pictures: path.join(os.homedir(), 'Pictures'),
      videos: path.join(os.homedir(), 'Movies'),
      exe: env.bundlePath,
      module: env.bundlePath,
    },
  };

  // --- session ---
  // What a session does in the engine, each command with the partition whose session it is; the default one, '', isn't named.
  // On WebKit1 the engine has one session, and all of these are about that.
  const sessionCommands = (partition) => {
    const own = (payload) => {
      const command = { ...payload };
      if (partition) command.partition = partition;
      else delete command.partition;
      return command;
    };
    const cookies = Object.assign(new EventEmitter(), {
      get: (filter) => {
        // The engine's substring filter can omit mixed-case matches. Apply the domain constraint here.
        const { domain, ...rest } = filter || {};
        if (domain != null && typeof domain !== 'string') return Promise.reject(new TypeError('Expected a domain string'));
        const pending = channel.call('cookies.get', own(rest));
        if (!domain) return pending;
        const normalize = (value) => value.replace(/^\./, '').toLowerCase();
        const wanted = normalize(domain);
        return pending.then((entries) => entries.filter((entry) => {
          const actual = normalize(entry.domain);
          return actual === wanted || actual.endsWith('.' + wanted);
        }));
      },
      set: (details) => channel.call('cookies.set', own(details)).then(() => {}),
      remove: (url, name) => channel.call('cookies.remove', own({ url, name })),
      flushStore: () => channel.call('cookies.flushStore', own()),
    });
    if (partition) {
      // The host tells of the default session's changes unasked
      cookies.once('newListener', () => channel.post('cookies.observe', own()));
    }
    const clear = (options) => channel.call('session.clearStorageData', own(options)).then(() => {});
    // The scripts that every page of the session runs before its own window's, from its next document on
    let preloads = [];
    const isRelative = (filePath) => typeof filePath === 'string' && !path.isAbsolute(filePath);
    const keepPreloads = (all) => {
      preloads = all;
      channel.post('session.setPreloads', own({
        scripts: all.filter(({ filePath }) => !isRelative(filePath)).map(({ filePath, type }) => ({ path: filePath, type })) }));
    };
    const acceptPreload = (filePath, type) => {
      askUse(channel, 'sessionPreload', { path: filePath, type });
      if (type === 'service-worker') throw new Error("A session's preload script of type service-worker isn't available here");
    };
    return {
      getPreloads: () => preloads.map(({ filePath }) => filePath),
      setPreloads(paths) {
        const all = [...paths];
        for (const filePath of all) {
          if (isRelative(filePath)) console.error(`preload script must have absolute path: ${filePath}`);
          else acceptPreload(filePath);
        }
        keepPreloads([...preloads.filter(({ id }) => id !== undefined), ...all.map((filePath) => ({ filePath }))]);
      },
      getPreloadScripts: () => preloads.filter(({ id }) => id !== undefined).map((script) => ({ ...script })),
      registerPreloadScript({ id = randomUUID(), type, filePath }) {
        if (preloads.some((script) => script.id === id)) throw new Error(`Cannot register preload script with existing ID '${id}'`);
        if (isRelative(filePath)) throw new Error(`Preload script must have absolute path: ${filePath}`);
        acceptPreload(filePath, type);
        keepPreloads([...preloads, { id, type, filePath }]);
        return id;
      },
      unregisterPreloadScript(id) {
        if (id === undefined || !preloads.some((script) => script.id === id)) throw new Error(`Cannot unregister preload script with non-existing ID '${id}'`);
        keepPreloads(preloads.filter((script) => script.id !== id));
      },
      cookies,
      clearCache: () => channel.call('session.clearCache', own()).then(() => {}),
      getCacheSize: () => channel.call('session.getCacheSize', own()).then((size) => size || 0),
      clearAuthCache: () => channel.call('session.clearAuthCache', own()).then(() => {}),
      clearData: clear,
      clearStorageData: clear,
      // The system proxy configuration is what URL loading actually consults.
      resolveProxy: (url) => channel.call('session.resolveProxy', own({ url: String(url) }))
        .then((result) => result || 'DIRECT'),
      downloadURL: (url) => channel.post('download.start', own({ url: String(url) })),
    };
  };
  const permissionHandlers = new Set();      // each kind that the app has set, by session
  const requestHandlers = new Map();         // partition -> its setPermissionRequestHandler's
  const downloadPaths = new Map();           // partition -> its setDownloadPath's
  const webRequestOf = createWebRequests(channel);
  const initialSettings = new Map();
  ctx.applySessionSettings = (contents) => initialSettings.get(contents.partition)(contents);
  // One for each partition. What an app sets in it is its own; only netLog's file is all of theirs.
  const createSession = (partition) => {
    const notePermissionHandler = (kind, handler) => {
      const its = JSON.stringify([kind, partition]);
      if (handler) permissionHandlers.add(its); else permissionHandlers.delete(its);
    };
    let userAgent = env.userAgent || '', spellCheckingEnabled = true;
    initialSettings.set(partition, (contents) => {
      if (userAgent !== ctx.userAgent) contents.setUserAgent(userAgent);
      if (!spellCheckingEnabled)
        channel.post('window.setSpellChecking', { windowId: contents.id, enabled: false });
    });
    const session = Object.assign(new EventEmitter(), {
      ...sessionCommands(partition),
      webRequest: webRequestOf(partition),
      // Records network activity to a file, which is what netLog is for.
      netLog: {
        get currentlyLogging() { return !!netLogState.path; },
        get currentlyLoggingPath() { return netLogState.path || ''; },
        startLogging(path) {
          netLogState.path = String(path);
          netLogState.entries = [];
          return Promise.resolve();
        },
        stopLogging() {
          const path = netLogState.path;
          if (!path) return Promise.resolve('');
          try {
            require('fs').writeFileSync(path, JSON.stringify(
              { log: { version: '1.2', entries: netLogState.entries } }, null, 2));
          } catch (err) { /* the caller still gets the path */ }
          netLogState.path = null;
          netLogState.entries = [];
          return Promise.resolve(path);
        },
      },
      serviceWorkers: Object.assign(new EventEmitter(), {
        getAllRunning: () => ({}),
        getFromVersionID: () => null,
        startWorkerForScope: () => Promise.reject(new Error('service workers are unavailable')),
      }),
      setPermissionRequestHandler(handler) {
        if (handler) requestHandlers.set(partition, handler); else requestHandlers.delete(partition);
        notePermissionHandler('request', handler);
      },
      // The engine asks none of these: EHEngine.h has a call for a request alone
      setPermissionCheckHandler(handler) { notePermissionHandler('check', handler); },
      setDevicePermissionHandler(handler) { notePermissionHandler('device', handler); },
      setBluetoothPairingHandler(handler) { notePermissionHandler('bluetooth', handler); },
      setDisplayMediaRequestHandler(handler) {
        compat.record('session.setDisplayMediaRequestHandler');
        notePermissionHandler('display media', handler);
      },
      setUSBProtectedClassesHandler(handler) {
        compat.record('session.setUSBProtectedClassesHandler');
        notePermissionHandler('USB classes', handler);
      },
      setCertificateVerifyProc: () => {},      // nor this
      clearHostResolverCache: () => Promise.resolve(),
      clearCodeCaches: () => Promise.resolve(),
      flushStorageData: () => {},
      getStoragePath: () => `${process.env.HOME}/Library/Caches/${env.appName}`,
      getBlobData: () => Promise.resolve(Buffer.alloc(0)),
      allowNTLMCredentialsForDomains: () => {},
      setSSLConfig: () => {},
      isPersistent: () => true,
      getSpellCheckerLanguages: () => ['en-US'],
      setSpellCheckerLanguages: () => {},
      getSpellCheckerDictionaryDownloadURL: () => '',
      setSpellCheckerDictionaryDownloadURL: () => {},
      listWordsInSpellCheckerDictionary: () => Promise.resolve([]),
      addWordToSpellCheckerDictionary: () => true,
      removeWordFromSpellCheckerDictionary: () => true,
      createInterruptedDownload: () => {},
      forceReloadProxyConfig: () => Promise.resolve(),
      closeAllConnections: () => Promise.resolve(),
      fetch: (input, init) => (typeof fetch === 'function'
        ? fetch(input, init) : Promise.reject(new Error('fetch unavailable'))),
      getUserAgent: () => userAgent,
      setUserAgent: (value) => { userAgent = String(value || userAgent); },
      setSpellCheckerEnabled: (enabled) => {
        spellCheckingEnabled = !!enabled;
        // WebKit keeps this per web view
        for (const window of BrowserWindow.getAllWindows()) if (ctx.partitionOf(window.webContents.session) === partition)
          channel.post('window.setSpellChecking', { windowId: window.id, enabled: !!enabled });
      },
      isSpellCheckerEnabled: () => spellCheckingEnabled,
      setProxy: () => Promise.resolve(),
      setDownloadPath: (path) => { downloadPaths.set(partition, path); },
    });
    session.setMaxListeners(0);
    return session;
  };
  const defaultSession = createSession('');
  const guardedSession = compat.guard('session', defaultSession);
  const partitionSessions = new Map();
  const partitions = new WeakMap();        // session -> partition
  const netLogState = { path: null, entries: [] };
  ctx.session = guardedSession;
  ctx.permissionHandlers = permissionHandlers;
  // Whether a page may, by its own session's handler, which may take its time; the first answer counts.
  // spec: electron/content/grammar.md "Handlers" -- with no handler the runtime denies, where Electron approves
  ctx.decidePermission = (webContents, permission, details, answer) => {
    const handler = requestHandlers.get(ctx.partitionOf(webContents.session));
    if (!handler) return answer(false);
    try { handler(webContents, permission, (granted) => answer(granted === true), details); } catch (error) { asUncaught(error); }
  };
  // The partition of what an app gives as a session; false if it is none.
  ctx.storeOf = (session) => (session === guardedSession || session === defaultSession ? '' : partitions.get(session) || false);
  ctx.partitionOf = (session) => partitions.get(session) || '';
  ctx.fromPartition = (partition) => {
    if (!partition) return guardedSession;
    if (!partitionSessions.has(partition)) askUse(channel, 'partition', { name: partition });
    return ctx.sessionNamed(partition);
  };
  // The one that a window has, which was accepted with it
  ctx.sessionNamed = (partition) => {
    if (!partition || partition === 'persist:') return guardedSession;
    if (!partitionSessions.has(partition)) {
      const session = compat.guard(`session(${partition})`, Object.assign(createSession(partition),
        { protocol: createProtocol(partition) }));
      partitionSessions.set(partition, session);
      partitions.set(session, partition);
    }
    return partitionSessions.get(partition);
  };

  // EHEngine.h setCookieObserver:'s cause, as this release of Electron calls it. Read in shell/browser/api/electron_api_cookies.cc:
  // v40.0.0 has "explicit" for every new cookie, v41.0.0 the three others. Measured at 28.3.3 and 44.12.2.
  const SET_CAUSES = { unchanged: 'inserted-no-change-overwrite', 'unchanged-value': 'inserted-no-value-change-overwrite' };
  function cookieCause(cause, removed) {
    if (cause === 'overwrite') return cause;      // WebKit1 says so of the new one, too
    if (removed || !(parseInt(process.versions.electron, 10) >= 41)) return 'explicit';
    return Object.hasOwn(SET_CAUSES, cause) ? SET_CAUSES[cause] : 'inserted';
  }
  // Apps listen for cookie changes to detect sign-in.
  channel.on('event:cookies.changed', ({ cookie, cause, removed, partition }) => {
    const session = partition ? partitionSessions.get(partition) : defaultSession;
    // In Electron a cookie always has a value, and an app may use it
    const whole = cookie && cookie.value === undefined ? { ...cookie, value: '' } : cookie;
    if (session) session.cookies.emit('changed', {}, whole, cookieCause(cause, removed), !!removed);
  });

  const app = createApp(ctx);
  ctx.app = app;
  const { BrowserWindow, BrowserView, WebContentsView, windows, handlersNow, reserveWindowId, adoptChild } = createBrowserWindow(ctx);
  ctx.windows = windows;

  // --- downloads ---
  const downloads = new Map();

  class DownloadItem extends EventEmitter {
    constructor(info) {
      super();
      this.id = info.downloadId;
      this.state = info.state || 'progressing';
      this.savePath = info.savePath || '';
      this.paused = false;
      this.changes = 0;          // how often the app has paused or resumed it
      this.startTime = Date.now() / 1000;
      Object.assign(this, {
        url: info.url || '', filename: info.filename || '',
        mimeType: info.mimeType || '', totalBytes: info.totalBytes || 0,
        receivedBytes: info.receivedBytes || 0,
      });
    }
    getURL() { return this.url; }
    getMimeType() { return this.mimeType; }
    getFilename() { return this.filename; }
    getTotalBytes() { return this.totalBytes; }
    getReceivedBytes() { return this.receivedBytes; }
    getCurrentBytesPerSecond() { return 0; }
    getPercentComplete() {
      return this.totalBytes ? Math.round((this.receivedBytes / this.totalBytes) * 100) : 0;
    }
    getState() { return this.state; }
    isDone() { return ['completed', 'cancelled', 'interrupted'].includes(this.state); }
    getSavePath() { return this.savePath; }
    // Honoured because the host asks before it picks a destination.
    setSavePath(path) { this.savePath = String(path || ''); }
    getSaveDialogOptions() { return this.saveDialogOptions || {}; }
    setSaveDialogOptions(options) { this.saveDialogOptions = options; }
    getStartTime() { return this.startTime; }
    getLastModifiedTime() { return ''; }
    getETag() { return ''; }
    getContentDisposition() { return ''; }
    getChain() { return [this.url]; }
    hasUserGesture() { return true; }
    isPaused() { return this.paused; }
    canResume() { return !!channel.callSync('download.canResume', { downloadId: this.id }); }
    pause() {
      this.changes++;
      const result = channel.callSync('download.pause', { downloadId: this.id }) || {};
      this.paused = !!result.paused;
    }
    resume() {
      // The host may have to wait for the engine, which can still be pausing it. Meanwhile it counts as resumed.
      const change = ++this.changes, was = this.paused;
      this.paused = false;
      channel.call('download.resume', { downloadId: this.id }).catch((err) => {
        console.error('[main] resume failed:', err && err.message);
      }).then((result) => {
        if (!(result && result.resumed) && change === this.changes && !this.isDone()) this.paused = was;
      });
    }
    cancel() {
      this.cancelled = true;
      channel.post('download.cancel', { downloadId: this.id });
    }
  }

  // Runs synchronously while the host waits, so a will-download handler can
  // still redirect or cancel the download the way Electron allows.
  channel.handle('download.willDownload', (info) => {
    let item = downloads.get(info.downloadId);
    if (!item) {
      item = new DownloadItem(info);
      downloads.set(info.downloadId, item);
    } else {
      Object.assign(item, { filename: info.filename || item.filename });
    }
    const event = { preventDefault: () => { event.defaultPrevented = true; }, defaultPrevented: false };
    const { partition = '' } = info, session = ctx.sessionNamed(partition);
    // The host doesn't say whose page it was, only whose session: it is taken for that session's first
    const webContents = [...windows.values()].map((window) => window.webContents).find((each) => each.session === session) || null;
    if (switches.debug)
      console.error(`[main] will-download: ${info.filename} of "${partition}", listeners=${session.listenerCount('will-download')}`);
    try { session.emit('will-download', event, item, webContents); }
    catch (err) { console.error('[main] will-download handler threw:', err && err.message); }
    if (event.defaultPrevented || item.cancelled) return { cancelled: true };
    const downloadPath = downloadPaths.get(partition);
    return { savePath: item.savePath || (downloadPath
      ? `${downloadPath}/${info.filename || 'download'}` : null) };
  });

  channel.on('event:download.updated', (info) => {
    const item = downloads.get(info.downloadId);
    if (!item) return;
    Object.assign(item, {
      receivedBytes: info.receivedBytes || item.receivedBytes,
      totalBytes: info.totalBytes || item.totalBytes,
      mimeType: info.mimeType || item.mimeType,
      filename: info.filename || item.filename,
      savePath: info.savePath || item.savePath,
      state: info.state || item.state,
    });
    item.emit('updated', {}, item.state);
  });

  channel.on('event:download.done', (info) => {
    const item = downloads.get(info.downloadId);
    if (!item) return;
    item.state = info.state || 'completed';
    Object.assign(item, { savePath: info.savePath || item.savePath });
    item.emit('done', {}, item.state);
    downloads.delete(info.downloadId);
  });

  // --- custom URL schemes ---
  // Registered schemes are served by an NSURLProtocol in the host, which asks
  // the handler registered here for each request.
  // spec: Electron 28.3.3 and 44.12.2 (run 52016099374, handlers): a session registers a scheme or intercepts it, and what is said or
  //       ended of the one leaves the other alone. A name is only itself, whatever its case. UNVERIFIED, read in v28.3.3's
  //       protocol_registry.cc: a second handler of a kind is refused, and the first stays.
  let schemeHandlers = [];             // of {partition, kind, name, handler}: kind is 'registered' or 'intercepted'
  const privilegedSchemes = new Map();
  const handlerOf = (partition, kind, name) =>
    schemeHandlers.find((each) => each.partition === partition && each.kind === kind && each.name === name);
  // The engine is asked for a scheme once, whatever its kind; and not for a name that no address has, as they are in lower case
  const concernsEngine = (partition, name) => /^[a-z][a-z0-9+.-]*$/.test(name)
    && !['registered', 'intercepted'].some((kind) => handlerOf(partition, kind, name));

  function addHandler(partition, kind, scheme, handler) {
    const name = String(scheme);
    if (handlerOf(partition, kind, name)) return false;
    const asks = concernsEngine(partition, name), added = { partition, kind, name, handler };
    schemeHandlers.push(added);          // first: a page may ask as soon as the engine has it
    const key = name.toLowerCase();
    const callPayload = {
      scheme: name, privileged: privilegedSchemes.has(key), partition: partition || undefined,
    };
    if (privilegedSchemes.has(key)) callPayload.privileges = privilegedSchemes.get(key);
    if (!asks || channel.callSync('protocol.register', callPayload)) return true;
    schemeHandlers = schemeHandlers.filter((each) => each !== added);
    return false;
  }

  function removeHandler(partition, kind, scheme) {
    const name = String(scheme), its = handlerOf(partition, kind, name);
    if (!its) return false;
    schemeHandlers = schemeHandlers.filter((each) => each !== its);
    if (!concernsEngine(partition, name)) return true;
    // An engine whose frames aren't attributed is WebKit1, and there all sessions have one table of schemes (EHProtocol.m)
    if (ctx.attributed || !schemeHandlers.some((each) => each.name === name)) channel.post('protocol.unregister', { scheme: name, partition: partition || undefined });
    return true;
  }

  // spec: Electron v28.3.3, lib/browser/api/protocol.ts isBuiltInScheme, read, and as measured there: the kind that handle, unhandle and
  //       isProtocolHandled are about
  const kindOf = (scheme) => (['http', 'https', 'file'].includes(String(scheme)) ? 'intercepted' : 'registered');

  // spec: electron/content/grammar.md "Each scheme's privileges are compared whole" -- the item of a scheme. PRIVILEGES are
  // Electron's, looked for by name as it does. BUILT_IN may lack a scheme that the engine has itself; its item is then one that a
  // receipt doesn't have.
  const PRIVILEGES = ['allowExtensions', 'allowServiceWorkers', 'bypassCSP', 'codeCache', 'corsEnabled', 'secure', 'standard', 'stream',
    'supportFetchAPI'];
  const BUILT_IN = new Set(['about', 'blob', 'chrome', 'chrome-extension', 'data', 'devtools', 'file', 'filesystem', 'ftp', 'http', 'https',
    'javascript', 'view-source', 'ws', 'wss']);
  function schemeItem(name, privileges) {
    if (BUILT_IN.has(name)) return 'built-in';
    const given = Object(privileges);
    return [...new Set([...PRIVILEGES, ...Object.keys(given)])].filter((each) => given[each]).sort().join('+') || 'none';
  }

  const createProtocol = (partition) => ({
    registerSchemesAsPrivileged(schemes) {
      const all = [...(schemes || [])].filter((entry) => entry && entry.scheme)
        .map(({ scheme, privileges }) => ({ name: String(scheme).toLowerCase(), privileges }));
      const items = all.map(({ name, privileges }) => ({ name, item: schemeItem(name, privileges) }));
      for (const { item } of items) askUse(channel, 'use', { name: 'scheme_privileges', item });
      for (const { name, item } of items) privilegedSchemes.set(name, item);
    },
    // Each variant differs only in what the handler is allowed to hand back.
    ...Object.fromEntries(['File', 'String', 'Buffer', 'Http', 'Stream'].flatMap((what) => [
      [`register${what}Protocol`, (scheme, handler) => addHandler(partition, 'registered', scheme, handler)],
      [`intercept${what}Protocol`, (scheme, handler) => addHandler(partition, 'intercepted', scheme, handler)],
    ])),
    unregisterProtocol: (scheme) => removeHandler(partition, 'registered', scheme),
    uninterceptProtocol: (scheme) => removeHandler(partition, 'intercepted', scheme),
    isProtocolRegistered: (scheme) => !!handlerOf(partition, 'registered', String(scheme)),
    isProtocolIntercepted: (scheme) => !!handlerOf(partition, 'intercepted', String(scheme)),
    handle: (scheme, handler) => {
      const handle = (request, callback) => {
        if (!request.uploadData) return handler(request, callback);
        const { url, method, headers, uploadData } = request;
        const posted = new Request(url, { method, headers, body: uploadData[0].bytes });
        return handler(posted, callback);
      };
      if (!addHandler(partition, kindOf(scheme), scheme, handle)) throw new Error(`Failed to register protocol: ${scheme}`);
    },
    unhandle: (scheme) => {
      if (!removeHandler(partition, kindOf(scheme), scheme)) throw new Error(`Failed to unhandle protocol: ${scheme}`);
    },
    isProtocolHandled: (scheme) => !!handlerOf(partition, kindOf(scheme), String(scheme)),
  });
  const protocolModule = createProtocol('');
  defaultSession.protocol = protocolModule;

  // Turns whatever a handler produced — Electron accepts several shapes — into
  // the response the host needs.
  async function resolveProtocolResult(handler, request) {
    const produced = await new Promise((resolve) => {
      let settled = false;
      const callback = (value) => { if (!settled) { settled = true; resolve(value); } };
      const returned = handler(request, callback);
      if (returned && typeof returned.then === 'function') returned.then(callback, () => callback(null));
    });
    if (!produced) return { error: 'the handler produced no response' };
    if (typeof produced === 'string') return { path: produced };
    if (Buffer.isBuffer(produced)) return { data: produced.toString('base64') };
    if (produced.error) return { error: String(produced.error.message || produced.error) };
    // A web Response, as protocol.handle takes.
    if (typeof produced.arrayBuffer === 'function') {
      const body = Buffer.from(await produced.arrayBuffer());
      const headers = {};
      if (produced.headers && typeof produced.headers.forEach === 'function')
        produced.headers.forEach((value, key) => { headers[key] = value; });
      return { data: body.toString('base64'), statusCode: produced.status || 200, headers };
    }
    const response = {
      statusCode: produced.statusCode || 200,
      headers: produced.headers || {},
      mimeType: produced.mimeType || produced.mineType || '',
    };
    if (produced.path) response.path = produced.path;
    else if (Buffer.isBuffer(produced.data)) response.data = produced.data.toString('base64');
    else if (typeof produced.data === 'string')
      response.data = Buffer.from(produced.data, 'utf8').toString('base64');
    else if (typeof produced.url === 'string') response.redirect = produced.url;
    return response;
  }

  channel.on('event:protocol.request', async (request) => {
    // The session is its page's. An engine that doesn't say which has the handler that came last, whosever it is
    const { partition } = request, ofIts = (each) => typeof partition !== 'string' || each.partition === partition;
    if (typeof request.bodyBase64 === 'string') {
      const { bodyBase64, ...details } = request;
      request = { ...details, uploadData: [{ bytes: Buffer.from(bodyBase64, 'base64') }] };
    }
    const name = String(request.scheme || '').toLowerCase();
    const its = (kind) => schemeHandlers.findLast((each) => each.kind === kind && each.name === name && ofIts(each));
    const { handler } = its('intercepted') || its('registered') || {};
    let response = { error: `no handler registered for ${request.scheme}:` };
    if (handler) {
      try { response = await resolveProtocolResult(handler, request); }
      catch (err) { response = { error: String(err && err.message) }; }
    }
    channel.post('protocol.respond', { requestId: request.requestId, ...response });
  });

  // The host asks before it opens a URL the page requested, so an app's
  // window-open handler gets its say. hooks: what each of the app's gave for the new window's page, which the host may refuse.
  // spec: Electron v28.3.3 and v44.12.2, lib/browser/api/web-contents.ts _callWindowOpenHandler, read -- what allows nothing, and
  //       its words for that
  const whyNoWindow = (decision, action) => {
    const mustBe = 'The window open handler response must be an object';
    if (typeof decision !== 'object') return `${mustBe}, but was instead of type '${typeof decision}'.`;
    if (decision === null) return `${mustBe}, but was instead null.`;
    return ['allow', 'deny'].includes(action) ? null : `${mustBe} with an 'action' property of 'allow' or 'deny'.`;
  };
  // The engine doesn't tell it, and an app may read its fields: an empty address is what a page that sends none has
  const referrerOf = () => ({ url: '', policy: 'strict-origin-when-cross-origin' });
  // spec: Chromium 120.0.6099.291, create_window.cc GetWindowFeaturesFromString, read -- any feature but noopener and noreferrer makes a
  //       popup, unless the page asks for every bar, or for popup=0. The engine tells of sizes, places, menubar and resizable only, so
  //       those two, and `popup` alone, are taken for the other.
  const openDetails = ({ url, frameName = '', viaLink = false, features = {} }) => ({
    url, frameName: /^_blank$/i.test(frameName) ? '' : frameName,
    disposition: !viaLink && Object.keys(features).length > 0 ? 'new-window' : 'foreground-tab', referrer: referrerOf(),
  });
  function childOptions({ show, width, height, title }) {
    const options = {};
    if (typeof show === 'boolean') options.show = show;
    if (Number.isSafeInteger(width) && width > 0) options.width = width;
    if (Number.isSafeInteger(height) && height > 0) options.height = height;
    if (isText(title)) options.title = title;
    return options;
  }
  channel.handle('window.openRequest', (request) => {
    const window = windows.get(request.windowId);
    if (!window) return { action: 'deny' };
    const handler = window.webContents.windowOpenHandler;
    const hooks = {};
    try {
      let override = {};
      if (handler) {
        const decision = handler({ ...openDetails(request), features: '' });
        const action = decision && typeof decision === 'object' && decision.action;
        const why = whyNoWindow(decision, action);
        if (why) console.error(why);
        if (why || action === 'deny') return { action: 'deny' };
        override = decision.overrideBrowserWindowOptions || {};
        hooks.setWindowOpenHandler = preferencesOf(override.webPreferences, ctx.storeOf).said;
      }
      // Both the hook and its getters can change the app's handlers.
      const options = request.child === true ? childOptions(override) : null;
      const answer = { action: 'allow', handlers: handlersNow(), hooks };
      if (options) {
        answer.options = options;
        answer.childId = reserveWindowId();
      }
      return answer;
    } catch (err) {
      asUncaught(err);
      return { action: 'deny' };
    }
  });

  channel.on('event:window.childCreated', (made) => {
    if (windows.has(made.windowId)) return;
    const opener = windows.get(made.openerId);
    if (!opener) {
      channel.post('window.destroy', { windowId: made.windowId });
      return;
    }
    const child = adoptChild(made);
    opener.webContents.emit('did-create-window', child, { ...openDetails(made), options: made.options });
  });

  // --- ipcMain ---
  const ipcMain = new EventEmitter();
  ipcMain.setMaxListeners(0);
  const invokeHandlers = new Map();
  ipcMain.handle = (channelName, fn) => {
    if (switches.debug) console.error(`[main] ipcMain.handle registered: ${channelName}`);
    return invokeHandlers.set(channelName, fn);
  };
  ipcMain.handleOnce = (channelName, fn) => invokeHandlers.set(channelName, fn);
  ipcMain.removeHandler = (channelName) => invokeHandlers.delete(channelName);

  function senderFor(windowId) {
    const window = windows.get(windowId);
    return window ? window.webContents : { send: () => {}, id: windowId };
  }

  function makeEvent(payload) {
    const sender = senderFor(payload.windowId);
    const senderFrame = payload.frame ? sender.frameOf(payload.frame) : sender.mainFrame;
    return {
      sender,
      // Apps validate the originating frame before trusting a message; without
      // this they reject their own IPC as coming from nowhere.
      senderFrame,
      // Apps cross-check these against the frame to detect a navigation between
      // send and receive, so they must agree with senderFrame.
      frameId: senderFrame.routingId,
      processId: senderFrame.processId,
      returnValue: undefined,
      ports: [],
      reply: (channelName, ...args) => (payload.frame ? senderFrame : sender).send(channelName, ...args),
      preventDefault: () => {},
    };
  }

  // Synchronous renderer messages block the host's main thread until this returns.
  channel.handle('ipc.rendererSync', (payload) => {
    const event = makeEvent(payload);
    ipcMain.emit(payload.channel, event, ...(codec.decodeArgs(payload.args, !!payload.frame) || []));
    return codec.encodeResult(event.returnValue === undefined ? null : event.returnValue, !!payload.frame);
  });

  // A stylesheet the page could not read itself, fetched for it so that the
  // drag regions it declares can be translated.
  invokeHandlers.set('__electron_fetch_css', async (event, url) => {
    const result = await channel.call('css.fetch', { url: String(url) });
    return (result && result.text) || '';
  });

  // The heartbeat feeds the responsiveness watchdog rather than the app.
  channel.on('event:ipc.rendererAsync', (payload) => {
    if (payload.channel !== '__electron_heartbeat') return;
    const window = windows.get(payload.windowId);
    if (window) window.noteHeartbeat();
  });

  // A promise that executeJavaScript handed back has settled in the page.
  channel.on('event:ipc.rendererAsync', (payload) => {
    if (payload.channel !== '__electron_eval_settled') return;
    const window = windows.get(payload.windowId);
    const args = codec.decodeArgs(payload.args, !!payload.frame);
    if (window) window.noteEvalSettled(args && args[0]);
  });

  // The page reports when it starts and stops making sound.
  channel.on('event:ipc.rendererAsync', (payload) => {
    if (payload.channel !== '__electron_audio_state') return;
    const window = windows.get(payload.windowId);
    const wireArgs = codec.decodeArgs(payload.args, !!payload.frame);
    const args = wireArgs && wireArgs[0];
    if (window) window.noteAudioState(!!(args && args.audible));
  });

  channel.on('event:ipc.rendererAsync', async (payload) => {
    if (payload.channel === '__electron_heartbeat') return;
    if (payload.channel === '__electron_audio_state') return;
    if (payload.channel === '__electron_eval_settled') return;
    if (switches.debug)
      console.error(`[main] ipc from renderer: ${payload.channel} (${payload.mode || 'send'}) ${
        /ERROR|error/.test(payload.channel) ? JSON.stringify(payload.args).slice(0, 1200) : ''}`);
    const event = makeEvent(payload);
    if (payload.mode === 'invoke' && payload.frame) {
      // To the document that asked, or to none: requestId says nothing in another one. The engine drops what comes too late.
      const answer = { windowId: payload.windowId, documentId: payload.frame.documentId, requestId: payload.requestId };
      try {
        const handler = invokeHandlers.get(payload.channel);
        if (!handler) {
          compat.record('ipcMain.handle missing', payload.channel);
          throw new Error(`No handler registered for '${payload.channel}'`);
        }
        const value = await handler(event, ...codec.decodeArgs(payload.args, true));
        channel.post('window.send', { ...answer, ok: true, value: codec.encodeResult(value, true) });
      } catch (err) {
        let why = 'Error';
        try { why = String(err); } catch { /* it has no text */ }
        try { channel.post('window.send', { ...answer, ok: false, value: why }); }
        catch (tooLong) { channel.post('window.send', { ...answer, ok: false, value: String(tooLong) }); }
      }
      return;
    }
    if (payload.mode === 'invoke') {
      const handler = invokeHandlers.get(payload.channel);
      let ok = true, value = null;
      if (!handler) {
        ok = false;
        value = `no handler registered for '${payload.channel}'`;
        compat.record('ipcMain.handle missing', payload.channel);
      } else {
        try { value = await handler(event, ...(codec.decodeArgs(payload.args) || [])); }
        catch (err) { ok = false; value = err && err.message; }
      }
      const answer = (...result) => senderFor(payload.windowId).send('__electron_invoke_reply', payload.requestId, ...result);
      try { answer(ok, codec.encodeResult(value)); }
      catch (err) { answer(false, codec.encodeResult(err.message)); }      // it is too long to send
      return;
    }
    if (switches.debug) {
      console.error(`[main] delivering ${payload.channel} to ${
        ipcMain.listenerCount(payload.channel)} listener(s); args=${
        JSON.stringify(payload.args).slice(0, 120)}`);
    }
    ipcMain.emit(payload.channel, event, ...(codec.decodeArgs(payload.args, !!payload.frame) || []));
  });

  // --- Tray ---
  // A real NSStatusItem in the menu bar.
  let nextTrayId = 1;
  const trays = new Map();

  class Tray extends EventEmitter {
    constructor(image) {
      super();
      this.id = nextTrayId++;
      this.destroyed = false;
      trays.set(this.id, this);
      channel.post('tray.create', { trayId: this.id, image: imagePath(image) });
    }
    setImage(image) { channel.post('tray.setImage', { trayId: this.id, image: imagePath(image) }); }
    setPressedImage(image) { this.setImage(image); }
    setToolTip(tooltip) {
      channel.post('tray.setToolTip', { trayId: this.id, tooltip: String(tooltip || '') });
    }
    setTitle(title) {
      channel.post('tray.setTitle', { trayId: this.id, title: String(title || '') });
    }
    getTitle() { return this.title || ''; }
    setContextMenu(menu) {
      this.contextMenu = menu;
      channel.post('tray.setContextMenu', { trayId: this.id, template: serializeMenu(menu) });
    }
    popUpContextMenu() { /* the status item shows its menu on click */ }
    closeContextMenu() {}
    setIgnoreDoubleClickEvents() {}
    getIgnoreDoubleClickEvents() { return false; }
    displayBalloon() { /* Windows-only in Electron */ }
    removeBalloon() {}
    focus() {}
    getBounds() { return { x: 0, y: 0, width: 22, height: 22 }; }
    isDestroyed() { return this.destroyed; }
    destroy() {
      this.destroyed = true;
      trays.delete(this.id);
      channel.post('tray.destroy', { trayId: this.id });
    }
  }

  // Accepts a path or a nativeImage, which is what apps pass interchangeably.
  function imagePath(image) {
    if (typeof image === 'string') return image;
    if (image && typeof image.getPath === 'function') return image.getPath();
    if (image && image.path) return image.path;
    return '';
  }

  channel.on('event:tray.click', ({ trayId }) => {
    const tray = trays.get(trayId);
    if (tray) tray.emit('click', {}, { x: 0, y: 0, width: 22, height: 22 });
  });

  // --- Menu ---
  // Menus are built two ways: from a template, and by constructing a Menu and
  // inserting items into it. Both have to work, and the item objects have to
  // stay live so click handlers and later mutation still apply.
  const clickHandlers = new Map();
  let nextMenuItemId = 1;

  class MenuItem {
    constructor(options = {}) {
      Object.assign(this, options);
      this.type = options.type || (options.submenu ? 'submenu' : 'normal');
      this.enabled = options.enabled !== false;
      this.visible = options.visible !== false;
      this.checked = !!options.checked;
      if (options.submenu && !(options.submenu instanceof Menu)) {
        this.submenu = Menu.buildFromTemplate(options.submenu);
      } else if (!options.submenu && options.role) {
        // A role that names a whole menu brings its own items.
        const standard = standardSubmenu(options.role);
        if (standard) {
          this.submenu = Menu.buildFromTemplate(standard);
          this.type = 'submenu';
        }
      }
    }
  }

  class Menu {
    constructor() { this.items = []; }
    append(item) { this.items.push(item instanceof MenuItem ? item : new MenuItem(item)); }
    insert(index, item) {
      this.items.splice(index, 0, item instanceof MenuItem ? item : new MenuItem(item));
    }
    getMenuItemById(id) {
      for (const item of this.items) {
        if (item.id === id) return item;
        if (item.submenu) {
          const found = item.submenu.getMenuItemById(id);
          if (found) return found;
        }
      }
      return null;
    }
    popup(options = {}) {
      channel.post('menu.popup', {
        windowId: options.window ? options.window.id : undefined,
        x: options.x, y: options.y,
        template: serializeMenu(this),
      });
      if (typeof options.callback === 'function') setImmediate(options.callback);
    }
    closePopup() { channel.post('menu.closePopup', {}); }
    static buildFromTemplate(template) {
      const menu = new Menu();
      for (const entry of template || []) {
        if (entry) menu.append(entry instanceof MenuItem ? entry : new MenuItem(entry));
      }
      return menu;
    }
    static setApplicationMenu(menu) {
      applicationMenuSetByApp = true;
      applyApplicationMenu(menu);
    }
    static getApplicationMenu() { return currentApplicationMenu; }
  }
  let currentApplicationMenu = null;
  let applicationMenuSetByApp = false;

  function applyApplicationMenu(menu) {
    clickHandlers.clear();
    nextMenuItemId = 1;
    currentApplicationMenu = menu || null;
    if (switches.debug)
      console.error('[main] setApplicationMenu -> ' + JSON.stringify(serializeMenu(menu).map(i => i.label)));
    channel.post('menu.setApplicationMenu', { template: serializeMenu(menu) });
  }

  // The submenus Electron fills in for the roles that name a whole menu, so
  // that {role: 'editMenu'} carries its items rather than opening onto nothing.
  function standardSubmenu(role) {
    switch (String(role).toLowerCase()) {
      case 'appmenu': return [
        { role: 'about' }, { type: 'separator' },
        { role: 'services', submenu: [] }, { type: 'separator' },
        { role: 'hide' }, { role: 'hideOthers' }, { role: 'unhide' },
        { type: 'separator' }, { role: 'quit' },
      ];
      case 'filemenu': return [{ role: 'close' }];
      case 'editmenu': return [
        { role: 'undo' }, { role: 'redo' }, { type: 'separator' },
        { role: 'cut' }, { role: 'copy' }, { role: 'paste' },
        { role: 'pasteAndMatchStyle' }, { role: 'delete' }, { role: 'selectAll' },
        { type: 'separator' },
        { label: 'Speech', submenu: [{ role: 'startSpeaking' }, { role: 'stopSpeaking' }] },
      ];
      case 'viewmenu': return [
        { role: 'reload' }, { role: 'forceReload' }, { type: 'separator' },
        { role: 'resetZoom' }, { role: 'zoomIn' }, { role: 'zoomOut' },
        { type: 'separator' }, { role: 'togglefullscreen' },
      ];
      case 'windowmenu': return [
        { role: 'minimize' }, { role: 'zoom' }, { type: 'separator' }, { role: 'front' },
      ];
      default: return null;
    }
  }

  // AppKit delivers a command key to a menu item's key equivalent, so an app
  // that never sets a menu has no Cmd+C, Cmd+V or Cmd+A at all. Electron
  // installs this one on ready for exactly that reason, and so does this.
  function defaultMenuTemplate() {
    return [
      { label: ctx.appName || 'App', role: 'appMenu' },
      { label: 'Edit', role: 'editMenu' },
      { label: 'View', role: 'viewMenu' },
      { label: 'Window', role: 'windowMenu' },
    ];
  }

  app.whenReady().then(() => {
    if (applicationMenuSetByApp) return;
    applyApplicationMenu(Menu.buildFromTemplate(defaultMenuTemplate()));
  });

  // An item given only a role carries no label of its own, and an item with an
  // empty title is an empty row in the menu, so the standard wording is filled
  // in. An app that supplies its own label keeps it.
  const ROLE_LABELS = {
    about: 'About $APP', services: 'Services', hide: 'Hide $APP',
    hideothers: 'Hide Others', unhide: 'Show All', quit: 'Quit $APP',
    undo: 'Undo', redo: 'Redo', cut: 'Cut', copy: 'Copy', paste: 'Paste',
    pasteandmatchstyle: 'Paste and Match Style', delete: 'Delete',
    selectall: 'Select All', startspeaking: 'Start Speaking',
    stopspeaking: 'Stop Speaking', reload: 'Reload', forcereload: 'Force Reload',
    toggledevtools: 'Toggle Developer Tools', resetzoom: 'Actual Size',
    zoomin: 'Zoom In', zoomout: 'Zoom Out', togglefullscreen: 'Enter Full Screen',
    minimize: 'Minimize', zoom: 'Zoom', close: 'Close Window',
    front: 'Bring All to Front',
  };

  function roleLabel(role) {
    const label = ROLE_LABELS[String(role || '').toLowerCase()];
    return label ? label.replace('$APP', ctx.appName || 'App') : '';
  }

  // Each item gets a wire id so the host can report which one was chosen.
  function serializeMenu(menu) {
    if (!menu || !Array.isArray(menu.items)) return [];
    return menu.items.map((item) => {
      const wireId = nextMenuItemId++;
      if (typeof item.click === 'function') clickHandlers.set(wireId, item);
      const ownLabel = (typeof item.label === 'string' && item.label) ? item.label : '';
      return {
        wireId,
        label: ownLabel || roleLabel(item.role),
        // The host renames an item it worded itself as the state it names
        // changes, which is how "Enter Full Screen" becomes "Exit Full Screen".
        roleLabel: !ownLabel || undefined,
        type: item.type || 'normal',
        role: typeof item.role === 'string' ? item.role : undefined,
        accelerator: typeof item.accelerator === 'string' ? item.accelerator : undefined,
        enabled: item.enabled !== false,
        visible: item.visible !== false,
        checked: !!item.checked,
        submenu: item.submenu ? serializeMenu(item.submenu) : undefined,
      };
    }).filter((item) => item.visible);
  }

  // BroadcastChannel does not exist in this engine, and its whole point is
  // cross-window delivery, so the main process relays between renderers.
  ipcMain.on('__electron_broadcast', (event, payload) => {
    if (!payload || !payload.name) return;
    for (const window of BrowserWindow.getAllWindows()) {
      if (window.webContents === event.sender) continue;
      window.webContents.send('__electron_broadcast_in', payload);
    }
  });

  channel.on('event:menu.click', (payload) => {
    const item = clickHandlers.get(payload.wireId);
    if (!item || typeof item.click !== 'function') return;
    const focused = BrowserWindow.getFocusedWindow();
    try { item.click(item, focused, {}); }
    catch (err) { console.error('[main] menu click handler threw:', err && err.stack || err); }
  });

  // --- crash reporting ---
  // Crashes are written to the app's crash directory, and uploaded if the app
  // configured a submit URL. Both the Node side and the host report here.
  const crashParameters = new Map();
  let crashOptions = null;

  function crashDirectory() {
    const directory = app.getPath('crashDumps');
    try { require('fs').mkdirSync(directory, { recursive: true }); } catch (err) { /* best effort */ }
    return directory;
  }

  function writeCrashReport(kind, detail) {
    const fs = require('fs');
    const report = {
      id: `${Date.now()}-${Math.round(Math.random() * 1e6)}`,
      date: new Date().toISOString(),
      process: kind,
      detail: String(detail || ''),
      version: env.appVersion,
      parameters: Object.fromEntries(crashParameters),
    };
    const file = `${crashDirectory()}/${report.id}.json`;
    try { fs.writeFileSync(file, JSON.stringify(report, null, 2)); } catch (err) { return null; }
    if (crashOptions && crashOptions.submitURL && crashOptions.uploadToServer !== false) {
      try {
        const request = electron.net.request({ method: 'POST', url: crashOptions.submitURL });
        request.setHeader('Content-Type', 'application/json');
        request.on('error', () => {});
        request.end(JSON.stringify(report));
        report.uploaded = true;
      } catch (err) { /* keep the local copy regardless */ }
    }
    return report;
  }

  const crashReporter = {
    start(options = {}) {
      crashOptions = options;
      for (const [key, value] of Object.entries(options.extra || {}))
        crashParameters.set(key, String(value));
      process.on('uncaughtException', (err) => writeCrashReport('browser', err && err.stack));
      process.on('unhandledRejection', (reason) =>
        writeCrashReport('browser', reason && (reason.stack || reason)));
      channel.on('event:app.nativeCrash', ({ detail }) => writeCrashReport('native', detail));
    },
    getLastCrashReport() {
      const reports = crashReporter.getUploadedReports();
      return reports.length ? reports[0] : null;
    },
    getUploadedReports() {
      const fs = require('fs');
      try {
        return fs.readdirSync(crashDirectory())
          .filter((name) => name.endsWith('.json'))
          .map((name) => {
            const parsed = JSON.parse(fs.readFileSync(`${crashDirectory()}/${name}`, 'utf8'));
            return { id: parsed.id, date: new Date(parsed.date) };
          })
          .sort((a, b) => b.date - a.date);
      } catch (err) { return []; }
    },
    getCrashesDirectory: () => crashDirectory(),
    addExtraParameter: (key, value) => crashParameters.set(String(key), String(value)),
    removeExtraParameter: (key) => crashParameters.delete(String(key)),
    getParameters: () => Object.fromEntries(crashParameters),
    setUploadToServer: (upload) => { if (crashOptions) crashOptions.uploadToServer = !!upload; },
    getUploadToServer: () => !!(crashOptions && crashOptions.uploadToServer !== false),
  };

  // --- power ---
  // Sleep, wake and screen lock come from NSWorkspace and the distributed
  // notification centre; idle time and battery state from IOKit.
  const powerMonitor = Object.assign(new EventEmitter(), {
    getSystemIdleTime: () => channel.callSync('power.getSystemIdleTime', {}) || 0,
    getSystemIdleState(threshold) {
      const idle = powerMonitor.getSystemIdleTime();
      if (powerMonitor.screenLocked) return 'locked';
      return idle >= (threshold || 0) ? 'idle' : 'active';
    },
    isOnBatteryPower: () => !!channel.callSync('power.isOnBatteryPower', {}),
    getCurrentThermalState: () => channel.callSync('power.getThermalState', {}) || 'unknown',
    screenLocked: false,
  });
  powerMonitor.setMaxListeners(0);
  // Defined after construction: Object.assign reads getters, which would
  // evaluate this before powerMonitor exists.
  Object.defineProperty(powerMonitor, 'onBatteryPower', {
    get: () => powerMonitor.isOnBatteryPower(),
    enumerable: true,
  });

  channel.on('event:power.event', ({ event }) => {
    if (event === 'lock-screen') powerMonitor.screenLocked = true;
    if (event === 'unlock-screen') powerMonitor.screenLocked = false;
    powerMonitor.emit(event);
  });

  const powerSaveBlocker = {
    started: new Set(),
    start(type) {
      const id = channel.callSync('power.startBlocker', { type: String(type) });
      if (typeof id === 'number' && id >= 0) powerSaveBlocker.started.add(id);
      return typeof id === 'number' ? id : -1;
    },
    stop(id) {
      channel.callSync('power.stopBlocker', { blockerId: id });
      return powerSaveBlocker.started.delete(id);
    },
    isStarted: (id) => powerSaveBlocker.started.has(id),
  };

  // --- system preferences ---
  let nextSubscriptionId = 1;
  const notificationSubscriptions = new Map();

  const systemPreferences = Object.assign(new EventEmitter(), {
    getUserDefault: (key, type) =>
      channel.callSync('systemPreferences.getUserDefault', { key: String(key), type }),
    setUserDefault: (key, type, value) =>
      channel.callSync('systemPreferences.setUserDefault', { key: String(key), value }),
    removeUserDefault: (key) =>
      channel.callSync('systemPreferences.removeUserDefault', { key: String(key) }),
    getAccentColor: () => channel.callSync('systemPreferences.getAccentColor', {}) || '007affff',
    getColor: (name) => channel.callSync('systemPreferences.getColor', { name: String(name) }) || '#000000',
    getSystemColor: (name) => systemPreferences.getColor(name),
    // This OS predates the system-wide dark appearance.
    isDarkMode: () => false,
    isInvertedColorScheme: () => false,
    isHighContrastColorScheme: () => false,
    getEffectiveAppearance: () => 'light',
    getAppLevelAppearance: () => 'light',
    setAppLevelAppearance: () => {},
    canPromptTouchID: () => false,
    promptTouchID: () => Promise.reject(new Error('Touch ID is not available')),
    isTrustedAccessibilityClient: () => true,
    // Camera and microphone access is unrestricted on this OS.
    getMediaAccessStatus: () => 'granted',
    askForMediaAccess: () => Promise.resolve(true),
    isSwipeTrackingFromScrollEventsEnabled: () => true,
    getAnimationSettings: () => ({
      shouldRenderRichAnimation: true,
      scrollAnimationsEnabledBySystem: true,
      prefersReducedMotion: false,
    }),
    subscribeNotification(name, callback) {
      const id = nextSubscriptionId++;
      notificationSubscriptions.set(id, { name, callback });
      channel.callSync('systemPreferences.subscribeNotification',
        { name: String(name || ''), subscriptionId: id });
      return id;
    },
    subscribeLocalNotification(name, callback) {
      return systemPreferences.subscribeNotification(name, callback);
    },
    subscribeWorkspaceNotification(name, callback) {
      return systemPreferences.subscribeNotification(name, callback);
    },
    unsubscribeNotification: (id) => notificationSubscriptions.delete(id),
    unsubscribeLocalNotification: (id) => notificationSubscriptions.delete(id),
    unsubscribeWorkspaceNotification: (id) => notificationSubscriptions.delete(id),
    postNotification: () => {},
    postLocalNotification: () => {},
    postWorkspaceNotification: () => {},
    registerDefaults: () => {},
  });
  systemPreferences.setMaxListeners(0);

  channel.on('event:systemPreferences.notification', ({ name, object }) => {
    for (const { name: subscribed, callback } of notificationSubscriptions.values()) {
      if (subscribed !== name || typeof callback !== 'function') continue;
      try { callback(name, {}, object); }
      catch (err) { console.error('[main] notification handler threw:', err && err.message); }
    }
  });

  // --- global shortcuts ---
  // Registered as Carbon hot keys, so they fire while other apps are frontmost.
  const shortcuts = new Map();       // id -> {accelerator, callback}
  let nextShortcutId = 1;

  const globalShortcut = {
    // The host knows which keys it can actually bind and whether the system
    // already has the combination, so its answer is the one reported back.
    register(accelerator, callback) {
      const id = nextShortcutId++;
      shortcuts.set(id, { accelerator, callback });
      const ok = !!channel.callSync('globalShortcut.register', { shortcutId: id, accelerator });
      if (!ok) shortcuts.delete(id);
      return ok;
    },
    registerAll(accelerators, callback) {
      for (const accelerator of accelerators || []) globalShortcut.register(accelerator, callback);
    },
    isRegistered(accelerator) {
      for (const entry of shortcuts.values()) if (entry.accelerator === accelerator) return true;
      return false;
    },
    unregister(accelerator) {
      for (const [id, entry] of shortcuts) {
        if (entry.accelerator !== accelerator) continue;
        shortcuts.delete(id);
        channel.post('globalShortcut.unregister', { shortcutId: id });
      }
    },
    unregisterAll() {
      shortcuts.clear();
      channel.post('globalShortcut.unregisterAll', {});
    },
  };

  channel.on('event:globalShortcut.pressed', ({ shortcutId }) => {
    const entry = shortcuts.get(shortcutId);
    if (!entry || typeof entry.callback !== 'function') return;
    try { entry.callback(); }
    catch (err) { console.error('[main] global shortcut handler threw:', err && err.stack); }
  });

  // --- dialog ---

  // A dialog stays up until the user answers it, so the synchronous variants
  // are given a deadline long enough to mean "however long that takes".
  const DIALOG_TIMEOUT = 24 * 60 * 60 * 1000;

  // Electron's dialogs take an optional parent window as the first argument;
  // with one the dialog is a sheet on that window, without one it is free
  // floating.
  const dialogArgs = (window, options) => {
    const parent = options === undefined ? null : window;
    const opts = (options === undefined ? window : options) || {};
    return {
      ...(parent && typeof parent.id === 'number' ? { windowId: parent.id } : {}),
      ...opts,
    };
  };

  // An icon arrives either as a nativeImage or as a path to one.
  const dialogIcon = (icon) => {
    if (!icon) return undefined;
    if (typeof icon === 'string') return { path: icon };
    if (typeof icon.toPNG === 'function') return { png: icon.toPNG().toString('base64') };
    return undefined;
  };

  const messageBoxPayload = (window, options) => {
    const args = dialogArgs(window, options);
    return {
      windowId: args.windowId,
      message: String(args.message || ''),
      detail: args.detail === undefined ? undefined : String(args.detail),
      type: args.type || 'none',
      buttons: args.buttons && args.buttons.length ? args.buttons.map(String) : ['OK'],
      defaultId: typeof args.defaultId === 'number' ? args.defaultId : 0,
      cancelId: typeof args.cancelId === 'number' ? args.cancelId
        : (args.buttons || []).findIndex((label) => /^(cancel|no)$/i.test(String(label))),
      checkboxLabel: args.checkboxLabel,
      checkboxChecked: !!args.checkboxChecked,
      icon: dialogIcon(args.icon),
    };
  };

  const filePayload = (window, options) => {
    const args = dialogArgs(window, options);
    return {
      windowId: args.windowId,
      title: args.title,
      message: args.message,
      buttonLabel: args.buttonLabel,
      defaultPath: args.defaultPath,
      nameFieldLabel: args.nameFieldLabel,
      showsTagField: args.showsTagField,
      filters: args.filters || [],
      properties: args.properties || [],
    };
  };

  const dialog = {
    showMessageBox: (window, options) =>
      channel.call('dialog.showMessageBox', messageBoxPayload(window, options), true)
        .then((result) => result || { response: 0, checkboxChecked: false }),
    showMessageBoxSync: (window, options) => {
      const result = channel.callSync(
        'dialog.showMessageBox', messageBoxPayload(window, options), DIALOG_TIMEOUT);
      return result ? result.response : 0;
    },
    showOpenDialog: (window, options) =>
      channel.call('dialog.showOpenDialog', filePayload(window, options), true)
        .then((result) => result || { canceled: true, filePaths: [] }),
    showOpenDialogSync: (window, options) => {
      const result = channel.callSync(
        'dialog.showOpenDialog', filePayload(window, options), DIALOG_TIMEOUT);
      return !result || result.canceled ? undefined : result.filePaths;
    },
    showSaveDialog: (window, options) =>
      channel.call('dialog.showSaveDialog', filePayload(window, options), true)
        .then((result) => result || { canceled: true, filePath: '' }),
    showSaveDialogSync: (window, options) => {
      const result = channel.callSync(
        'dialog.showSaveDialog', filePayload(window, options), DIALOG_TIMEOUT);
      return !result || result.canceled ? undefined : result.filePath;
    },
    showErrorBox: (title, content) => {
      channel.callSync('dialog.showMessageBox', {
        type: 'error', message: String(title), detail: String(content), buttons: ['OK'],
        defaultId: 0, cancelId: -1,
      }, DIALOG_TIMEOUT);
    },
    showCertificateTrustDialog: (window, options) => {
      const args = dialogArgs(window, options);
      return channel.call('dialog.showCertificateTrustDialog', {
        windowId: args.windowId,
        certificate: (args.certificate && args.certificate.data) || '',
        message: args.message ? String(args.message) : '',
      }, true).then(() => undefined);
    },
  };

  // The one net module, shared by the app and by anything here that makes a
  // request of its own.
  const net = createNet(channel, (entry) => {
    if (netLogState.path) netLogState.entries.push(entry);
  }, (options) => ctx.partitionOf(options.session || ctx.fromPartition(options.partition)));

  // What contentTracing collects while it is recording.
  const traceState = { recording: false, events: [], startedAt: 0 };
  channel.on('trace', (entry) => {
    if (!traceState.recording) return;
    traceState.events.push({
      name: entry.name, cat: entry.category, ph: entry.phase || 'X',
      ts: (entry.timestamp - traceState.startedAt) * 1000,
      dur: (entry.duration || 0) * 1000,
      pid: process.pid, tid: 1,
      args: entry.args || {},
    });
  });

  // --- ShareMenu ---

  // The system share sheet, shown from the window the app names.
  class ShareMenu {
    constructor(sharingItem = {}) { this.sharingItem = sharingItem; }
    popup(options = {}) {
      const item = this.sharingItem || {};
      channel.post('share.showPicker', {
        windowId: options.window ? options.window.id : undefined,
        x: options.x, y: options.y,
        texts: item.texts || [],
        urls: item.urls || [],
        filePaths: item.filePaths || [],
      });
    }
    closePopup() {}
  }

  // --- webFrameMain ---

  const webFrameMain = {
    // A converted app runs its pages one frame deep, so the frame being asked
    // for is the main frame of whichever page has that id.
    fromId: (processId, routingId) => {
      for (const window of BrowserWindow.getAllWindows()) {
        const frame = window.webContents.mainFrame;
        if (frame.processId === processId && frame.routingId === routingId) return frame;
      }
      return null;
    },
  };

  // --- autoUpdater ---

  // The feed really is checked, but an update published for the app's own
  // Electron build cannot run on this system: installing one would replace the
  // converted bundle with a binary that will not start. So a newer version is
  // reported as no update, with the version that was skipped logged.
  const autoUpdater = Object.assign(new EventEmitter(), {
    setFeedURL(options) {
      autoUpdater.feedURL = typeof options === 'string' ? options : (options && options.url) || '';
      autoUpdater.feedHeaders = (options && options.headers) || {};
    },
    getFeedURL: () => autoUpdater.feedURL || '',
    checkForUpdates() {
      if (!autoUpdater.feedURL) {
        setImmediate(() => autoUpdater.emit('error', new Error('no feed URL has been set')));
        return;
      }
      autoUpdater.emit('checking-for-update');
      const request = net.request({ method: 'GET', url: autoUpdater.feedURL });
      for (const name of Object.keys(autoUpdater.feedHeaders || {}))
        request.setHeader(name, autoUpdater.feedHeaders[name]);
      let body = '';
      request.on('response', (response) => {
        response.on('data', (chunk) => { body += chunk.toString(); });
        response.on('end', () => {
          if (response.statusCode === 204) {
            autoUpdater.emit('update-not-available');
            return;
          }
          let feed = null;
          try { feed = JSON.parse(body); } catch (err) { /* not a Squirrel feed */ }
          const version = feed && (feed.name || feed.version);
          if (version && version !== ctx.appVersion) {
            console.error(`[main] update ${version} is available but cannot be installed over ` +
              'a converted app, so it is being skipped');
          }
          autoUpdater.emit('update-not-available');
        });
      });
      request.on('error', (err) => autoUpdater.emit('error', err));
      request.end();
    },
    quitAndInstall() {
      // Nothing was staged, so this is the quit half on its own.
      app.quit();
    },
  });

  // --- contentTracing ---

  // Records what the app actually does across the bridge, written in the trace
  // format the Chrome tracing viewer reads.
  const contentTracing = {
    getCategories: () => Promise.resolve(['ipc', 'navigation', 'devtools.timeline']),
    startRecording(options) {
      traceState.events = [];
      traceState.recording = true;
      traceState.startedAt = Date.now();
      return Promise.resolve();
    },
    stopRecording(resultPath) {
      traceState.recording = false;
      const target = resultPath ||
        path.join(os.tmpdir(), `trace-${Date.now()}.json`);
      try {
        require('fs').writeFileSync(target, JSON.stringify({
          traceEvents: traceState.events,
          displayTimeUnit: 'ms',
        }));
      } catch (err) { return Promise.reject(err); }
      traceState.events = [];
      return Promise.resolve(target);
    },
    getTraceBufferUsage: () => Promise.resolve({ value: traceState.events.length, percentage: 0 }),
  };

  // --- inAppPurchase ---

  // Purchases run through the Mac App Store, which a converted bundle is not
  // distributed by, so the store reports it cannot take payments.
  const inAppPurchase = Object.assign(new EventEmitter(), {
    canMakePayments: () => !!channel.callSync('storeKit.canMakePayments', {}),
    getReceiptURL: () => channel.callSync('storeKit.getReceiptURL', {}) || '',
    purchaseProduct: () => Promise.resolve(false),
    getProducts: () => Promise.resolve([]),
    finishAllTransactions: () => {},
    finishTransactionByDate: () => {},
  });

  // --- shell / clipboard / screen ---
  const shell = {
    openExternal: (url) => channel.call('shell.openExternal', { url: String(url) }).then(() => {}),
    openPath: (path) => channel.call('shell.openPath', { path: String(path) })
      .then((error) => error || ''),
    showItemInFolder: (path) => channel.post('shell.showItemInFolder', { path: String(path) }),
    beep: () => channel.post('shell.beep', {}),
    trashItem: (path) => channel.call('shell.trashItem', { path: String(path) })
      .then((ok) => { if (!ok) throw new Error(`could not move ${path} to the trash`); }),
    // Shortcut links are a Windows concept; Electron throws on macOS too.
    writeShortcutLink() { throw new Error('shortcut links are only available on Windows'); },
    readShortcutLink() { throw new Error('shortcut links are only available on Windows'); },
  };

  const nativeImage = createNativeImage(channel);
  ctx.nativeImage = nativeImage;
  ctx.serializeMenu = (menu) => serializeMenu(menu);

  // The whole clipboard, on NSPasteboard. Every read is synchronous because
  // Electron's is.
  const clipboard = {
    readText: (type) => channel.callSync('clipboard.read', { what: 'text', pasteboard: type }) || '',
    writeText: (text, type) =>
      channel.callSync('clipboard.write', { data: { text: String(text) }, pasteboard: type }),
    readHTML: (type) => channel.callSync('clipboard.read', { what: 'html', pasteboard: type }) || '',
    writeHTML: (markup, type) =>
      channel.callSync('clipboard.write', { data: { html: String(markup) }, pasteboard: type }),
    readRTF: (type) => {
      const encoded = channel.callSync('clipboard.read', { what: 'rtf', pasteboard: type });
      return encoded ? Buffer.from(encoded, 'base64').toString('utf8') : '';
    },
    writeRTF: (text, type) => channel.callSync('clipboard.write', {
      data: { rtf: Buffer.from(String(text), 'utf8').toString('base64') }, pasteboard: type }),
    readImage: (type) => {
      const encoded = channel.callSync('clipboard.read', { what: 'image', pasteboard: type });
      return nativeImage.createFromBuffer(encoded ? Buffer.from(encoded, 'base64') : Buffer.alloc(0));
    },
    writeImage: (image, type) => channel.callSync('clipboard.write', {
      data: { image: image && image.toPNG ? image.toPNG().toString('base64') : '' },
      pasteboard: type }),
    readBookmark: (type) =>
      channel.callSync('clipboard.read', { what: 'bookmark', pasteboard: type }) || { title: '', url: '' },
    writeBookmark: (title, url, type) =>
      channel.callSync('clipboard.write', { data: { bookmark: String(url) }, pasteboard: type }),
    readFindText: () => channel.callSync('clipboard.read', { what: 'text', pasteboard: 'find' }) || '',
    writeFindText: (text) =>
      channel.callSync('clipboard.write', { data: { text: String(text) }, pasteboard: 'find' }),
    read: (format) =>
      channel.callSync('clipboard.read', { what: 'custom', format: String(format) }) || '',
    readBuffer: (format) => Buffer.from(
      channel.callSync('clipboard.read', { what: 'custom', format: String(format) }) || '', 'utf8'),
    writeBuffer: (format, buffer, type) => channel.callSync('clipboard.write', {
      data: { custom: { [String(format)]: Buffer.from(buffer).toString('utf8') } }, pasteboard: type }),
    write: (data, type) => channel.callSync('clipboard.write', {
      data: {
        text: data.text, html: data.html,
        bookmark: data.bookmark,
        image: data.image && data.image.toPNG ? data.image.toPNG().toString('base64') : undefined,
        rtf: data.rtf ? Buffer.from(String(data.rtf), 'utf8').toString('base64') : undefined,
      }, pasteboard: type }),
    clear: (type) => channel.callSync('clipboard.clear', { pasteboard: type }),
    availableFormats: (type) =>
      channel.callSync('clipboard.read', { what: 'formats', pasteboard: type }) || [],
    has: (format, type) =>
      !!channel.callSync('clipboard.has', { format: String(format), pasteboard: type }),
  };

  // Live display information from NSScreen, with the geometry converted to the
  // top-left origin Electron reports.
  const screen = Object.assign(new EventEmitter(), {
    getAllDisplays() { return readDisplays().displays; },
    getPrimaryDisplay() {
      const { displays, primaryId } = readDisplays();
      return displays.find((d) => d.id === primaryId) || displays[0] || emptyDisplay();
    },
    getCursorScreenPoint() {
      return channel.callSync('screen.getCursorScreenPoint', {}) || { x: 0, y: 0 };
    },
    getDisplayNearestPoint(point) {
      const displays = readDisplays().displays;
      let best = displays[0] || emptyDisplay();
      let bestDistance = Infinity;
      for (const display of displays) {
        const { x, y, width, height } = display.bounds;
        const dx = Math.max(x - point.x, 0, point.x - (x + width));
        const dy = Math.max(y - point.y, 0, point.y - (y + height));
        const distance = dx * dx + dy * dy;
        if (distance < bestDistance) { bestDistance = distance; best = display; }
      }
      return best;
    },
    getDisplayMatching(rect) {
      // The display covering the largest part of the rectangle, as Electron does.
      const displays = readDisplays().displays;
      let best = displays[0] || emptyDisplay();
      let bestArea = -1;
      for (const display of displays) {
        const b = display.bounds;
        const overlapWidth = Math.max(0, Math.min(b.x + b.width, rect.x + rect.width) - Math.max(b.x, rect.x));
        const overlapHeight = Math.max(0, Math.min(b.y + b.height, rect.y + rect.height) - Math.max(b.y, rect.y));
        const area = overlapWidth * overlapHeight;
        if (area > bestArea) { bestArea = area; best = display; }
      }
      return best;
    },
    // macOS works in points throughout, so these are identities.
    screenToDipPoint: (point) => ({ ...point }),
    dipToScreenPoint: (point) => ({ ...point }),
    screenToDipRect: (window, rect) => ({ ...rect }),
    dipToScreenRect: (window, rect) => ({ ...rect }),
  });
  screen.setMaxListeners(0);

  function emptyDisplay() {
    return { id: 0, label: '', bounds: { x: 0, y: 0, width: 0, height: 0 },
             workArea: { x: 0, y: 0, width: 0, height: 0 },
             size: { width: 0, height: 0 }, workAreaSize: { width: 0, height: 0 },
             scaleFactor: 1, rotation: 0, internal: false, touchSupport: 'unavailable',
             accelerometerSupport: 'unknown', colorSpace: 'srgb', colorDepth: 24,
             depthPerComponent: 8, monochrome: false, detected: true, displayFrequency: 60 };
  }

  let displayCache = null;
  function readDisplays() {
    if (!displayCache) displayCache = channel.callSync('screen.getDisplays', {}) || { displays: [] };
    return displayCache;
  }

  channel.on('event:screen.changed', ({ displays }) => {
    const previous = displayCache ? displayCache.displays : [];
    displayCache = { displays, primaryId: displays[0] && displays[0].id };
    const byId = (list) => new Map(list.map((d) => [d.id, d]));
    const before = byId(previous), after = byId(displays);
    for (const [id, display] of after) {
      if (!before.has(id)) screen.emit('display-added', {}, display);
      else if (JSON.stringify(before.get(id)) !== JSON.stringify(display))
        screen.emit('display-metrics-changed', {}, display, ['bounds', 'workArea', 'scaleFactor']);
    }
    for (const [id, display] of before) {
      if (!after.has(id)) screen.emit('display-removed', {}, display);
    }
  });

  // --- remaining surface, stubbed but recorded ---
  const nativeTheme = Object.assign(new EventEmitter(), {
    shouldUseDarkColors: false, themeSource: 'system',
    shouldUseHighContrastColors: false, shouldUseInvertedColorScheme: false,
  });

  // Delivered through NSUserNotificationCenter.
  let nextNotificationId = 1;
  const liveNotifications = new Map();

  class Notification extends EventEmitter {
    constructor(options = {}) {
      super();
      this.id = nextNotificationId++;
      this.title = options.title || '';
      this.subtitle = options.subtitle || '';
      this.body = options.body || '';
      this.silent = !!options.silent;
      this.hasReply = !!options.hasReply;
      this.replyPlaceholder = options.replyPlaceholder || '';
      this.actions = options.actions || [];
      this.closeButtonText = options.closeButtonText || '';
      this.urgency = options.urgency || 'normal';
      this.timeoutType = options.timeoutType || 'default';
    }
    show() {
      liveNotifications.set(this.id, this);
      channel.post('notification.show', {
        notificationId: this.id, title: this.title, subtitle: this.subtitle,
        body: this.body, silent: this.silent, hasReply: this.hasReply,
        replyPlaceholder: this.replyPlaceholder,
        actions: this.actions.map((a) => ({ type: a.type || 'button', text: a.text || '' })),
      });
      this.emit('show', {});
    }
    close() {
      channel.post('notification.close', { notificationId: this.id });
      liveNotifications.delete(this.id);
      this.emit('close', {});
    }
    static isSupported() { return true; }
  }

  channel.on('event:notification.click', ({ notificationId }) => {
    const notification = liveNotifications.get(notificationId);
    if (notification) notification.emit('click', {});
  });
  channel.on('event:notification.reply', ({ notificationId, reply }) => {
    const notification = liveNotifications.get(notificationId);
    if (notification) notification.emit('reply', {}, reply);
  });
  channel.on('event:notification.action', ({ notificationId }) => {
    const notification = liveNotifications.get(notificationId);
    if (notification) notification.emit('action', {}, 0);
  });

  const electron = {
    app,
    net,
    BrowserWindow,
    BrowserView,
    WebContentsView,
    // The window base class the view APIs are built on; a BrowserWindow is one
    // with a page of its own already inside it.
    BaseWindow: BrowserWindow,
    View: WebContentsView,
    ipcMain,
    Menu,
    MenuItem,
    dialog,
    shell,
    clipboard,
    screen,
    nativeTheme,
    nativeImage,
    Notification,
    session: {
      defaultSession: guardedSession,
      // Electron returns a distinct Session per partition, and apps compare
      // identity against defaultSession to decide how much to trust a message.
      // Handing back one shared object collapses that distinction.
      fromPartition: ctx.fromPartition,
      fromPath: (path) => {
        askUse(channel, 'path');
        return ctx.sessionNamed(`path:${path}`);
      },
    },
    protocol: protocolModule,
    powerMonitor,
    powerSaveBlocker,
    globalShortcut,
    systemPreferences,
    // AES-256 with a key held in the login keychain.
    safeStorage: {
      isEncryptionAvailable: () => !!channel.callSync('safeStorage.isAvailable', {}),
      getSelectedStorageBackend: () => 'keychain_access',
      setUsePlainTextEncryption: () => {},
      encryptString(text) {
        const encoded = channel.callSync('safeStorage.encrypt', { text: String(text) });
        if (!encoded) throw new Error('encryption is not available');
        return Buffer.from(encoded, 'base64');
      },
      decryptString(buffer) {
        const text = channel.callSync('safeStorage.decrypt',
          { data: Buffer.from(buffer).toString('base64') });
        if (text === null || text === undefined) throw new Error('the value could not be decrypted');
        return text;
      },
    },
    autoUpdater,
    crashReporter,
    Tray,
    TouchBar,
    ShareMenu,
    webFrameMain,
    utilityProcess: createUtilityProcess(channel, handlersNow),
    MessageChannelMain,
    MessagePortMain,
    contentTracing,
    desktopCapturer: {
      getSources: (options) => {
        const opts = options || {};
        const thumbnail = opts.thumbnailSize || { width: 150, height: 150 };
        return channel.call('desktop.getSources', {
          types: opts.types || ['screen'],
          thumbnailWidth: thumbnail.width,
          thumbnailHeight: thumbnail.height,
        }).then((result) => (result && result.sources ? result.sources : []).map((source) => ({
          id: source.id,
          name: source.name,
          display_id: source.display_id,
          thumbnail: nativeImage.createFromBuffer(Buffer.from(source.thumbnail || '', 'base64')),
          appIcon: source.appIcon
            ? nativeImage.createFromBuffer(Buffer.from(source.appIcon, 'base64'))
            : null,
        })));
      },
      // Capturing a source at full size, which is what a page would otherwise
      // get from a media stream.
      capture: (sourceId) => channel.call('desktop.capture', { sourceId })
        .then((result) => nativeImage.createFromBuffer(
          Buffer.from((result && result.png) || '', 'base64'))),
    },
    inAppPurchase,
    webContents: {
      getAllWebContents: () => BrowserWindow.getAllWindows().map((w) => w.webContents),
      fromId: (id) => { const w = BrowserWindow.fromId(id); return w ? w.webContents : null; },
      getFocusedWebContents: () => {
        const w = BrowserWindow.getFocusedWindow();
        return w ? w.webContents : null;
      },
    },
  };

  if (switches.trace) traceModules(electron);
  return electron;
}

// Logs calls into the shim's module-level functions, which is how a silent
// startup stall is narrowed down to its last successful API call.
function traceModules(electron) {
  for (const moduleName of ['app', 'screen', 'dialog', 'shell', 'clipboard', 'Menu', 'net']) {
    const target = electron[moduleName];
    if (!target) continue;
    for (const key of Object.keys(target)) {
      const original = target[key];
      if (typeof original !== 'function') continue;
      try {
        target[key] = function (...args) {
          console.error(`[trace] ${moduleName}.${key}()`);
          return original.apply(this, args);
        };
      } catch (err) { /* frozen members stay as they are */ }
    }
  }
}

module.exports = { build };
