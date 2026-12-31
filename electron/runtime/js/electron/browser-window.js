'use strict';
const { EventEmitter } = require('events');
const { STATUS_CODES } = require('http');
const codec = require('../codec');
const compat = require('../compat');
const switches = require('../switches');
const { askHost } = require('./ask-host');
const { preferencesOf } = require('./creation');
const { lets } = require('./listeners');

// EH_TRACE logs every shim method an app calls, so a startup that stalls
// silently can be traced to its last successful call.
function traceMethods(prototype, label) {
  if (!switches.trace) return;
  for (const name of Object.getOwnPropertyNames(prototype)) {
    if (name === 'constructor') continue;
    const descriptor = Object.getOwnPropertyDescriptor(prototype, name);
    if (!descriptor || typeof descriptor.value !== 'function') continue;
    const original = descriptor.value;
    Object.defineProperty(prototype, name, {
      ...descriptor,
      value: function (...args) {
        console.error(`[trace] ${label}.${name}()`);
        return original.apply(this, args);
      },
    });
  }
}

// The error that loadURL's promise rejects with, as Electron makes it.
// spec: load-test.js, GENUINE -- what Electron 28.3.3 and 44.12.2 did
function loadError(name, number, url) {
  return Object.assign(new Error(`${name} (${number}) loading '${String(url).slice(0, 2048)}'`),
    { errno: number, code: name, url });
}
// spec: Electron electron_api_web_contents.cc RunBeforeUnloadDialog -- whether a loadURL that the page's beforeunload stops is told as
// aborted: 44.12.2 does and 28.3.3 doesn't, measured in run 52016099374; since v39.2.4, by reading it and v39.2.3
function tellsOfStaying() {
  const [major, minor, patch] = String(process.versions.electron).split('.').map((part) => parseInt(part, 10));
  return major > 39 || (major === 39 && (minor > 2 || (minor === 2 && patch >= 4)));
}
// The engine's code (NSURLError) for a load that was stopped, refused or replaced, WebKit's for one that became a download, and
// what Electron calls a server that isn't there. Other failures keep the engine's code and words.
const CANCELLED = new Set([-999, 102]);
const INVALID = -1000;
// How long, in ms, a load that was cut short waits to hear whether the page goes elsewhere instead, which only decides the error;
// and a reload for its start, after the end of what was under way.
const CUT_LOAD_WAITS = 200;
const FAILURES = new Map([[-1004, ['ERR_CONNECTION_REFUSED', -102]]]);

const withoutFragment = (url) => {
  try { url = new URL(url).href; } catch { /* as it is, then */ }
  return url.split('#')[0];
};

function createBrowserWindow(ctx) {
  const windows = new Map();
  // The pages of destroyed windows that haven't told of their own end yet. The app's end doesn't come before it: this process may be
  // gone a turn later.
  const untold = new Set();
  const tellDestroyed = (webContents) => { if (untold.delete(webContents)) lets(webContents, 'destroyed'); };
  ctx.finishDestroyed = () => { for (const each of untold) tellDestroyed(each); };
  // A number for each subframe that has sent something
  const subframes = new Map();
  function subframeNumber(frameId) {
    if (!subframes.has(frameId)) subframes.set(frameId, subframes.size + 2);
    return subframes.get(frameId);
  }
  let nextWindowId = 1;
  const reserveWindowId = () => nextWindowId++;
  let nextInsertedCSSKey = 1;
  // Whether this engine tells of a parsed document (EHEngine.h viewDOMDidLoad:). Only its first one shows that it does.
  let tellsOfParsing = false;
  // How long a loaded page may go without a heartbeat before it counts as
  // stopped. Long enough that ordinary heavy work never trips it.
  const UNRESPONSIVE_AFTER = 30000;

  class WebContents extends EventEmitter {
    #queuedReplays = new Set();
    // session: the object that the app gave, if any; partition: the name of the one that its page has
    constructor(window, session, partition) {
      super();
      this.setMaxListeners(0);
      this.window = window;
      this.id = window.id;
      this.frames = new Map();         // by document and frame, those that have sent something
      this.main = this.newFrame(1);
      // A window created with its own session must report that session, not the
      // default one; apps use the difference as a trust signal.
      this.session = session || (partition ? ctx.sessionNamed(partition) : ctx.session);
      this.partition = partition;
      if (switches.debug) {
        console.error(`[main] webContents ${this.id} session: requested=${!!session} ` +
          `isDefault=${this.session === ctx.session} type=${typeof this.session}`);
      }
    }
    send(channel, ...args) {
      if (switches.debug && !/heartbeat|ping/i.test(channel))
        console.error(`[main] -> renderer ${this.window.id}: ${channel}`);
      this.sendTo(undefined, channel, args);
    }
    // documentId: to no other document than that one, or undefined.
    sendTo(documentId, channel, args) {
      ctx.channel.post('window.send',
        { windowId: this.window.id, documentId, channel, args: codec.encodeArgs(args, ctx.attributed) });
    }
    postMessage(channel, message) { this.send(channel, message); }
    // WebKit hands back a string, so the result is serialised in the page and
    // parsed here. A promise is left pending until the page reports it settled.
    // documentId: not in any other document than that one.
    executeJavaScript(script, userGesture, documentId) {
      if (ctx.attributed)      // EHWKEngine.h: the engine awaits the value itself, and says what a script threw
        return ctx.channel.call('window.executeJavaScript', { windowId: this.window.id, documentId, script: String(script), reports: true })
          .then((text) => codec.decodeResult(text));
      const wrapped =
        `(function(){var __r;try{__r=(0,eval)(${JSON.stringify(String(script))});}` +
        `catch(e){return JSON.stringify({e:String((e&&e.message)||e)});}` +
        `if(__r&&typeof __r.then==='function'){` +
        `if(typeof window.__electronSettleEval!=='function')return '{}';` +
        `var id=(window.__electronEvalId=(window.__electronEvalId||0)+1);` +
        `__r.then(function(v){window.__electronSettleEval(id,{v:v});},` +
        `function(e){window.__electronSettleEval(id,{e:String((e&&e.message)||e)});});` +
        `return JSON.stringify({pending:id});}` +
        `try{return JSON.stringify({v:__r})||'{}';}catch(e){return '{}';}})()`;
      return ctx.channel.call('window.executeJavaScript',
        { windowId: this.window.id, script: wrapped }).then((raw) => {
        const result = codec.decodeEvalResult(raw);
        if (result.e !== undefined) throw new Error(result.e);
        if (result.pending !== undefined) return this.window.awaitEval(result.pending);
        return result.v;
      });
    }
    loadURL(url) { return this.window.loadURL(url); }
    // Kept up to date by navigation events, including the ones a step through
    // the back and forward list produces, so this never has to ask the host.
    getURL() { return this.window.currentURL || ''; }
    getTitle() { return this.window.currentTitle || ''; }
    isLoading() { return !!this.window.pendingLoad || this.window.loading; }
    isLoadingMainFrame() { return this.isLoading(); }
    isDestroyed() { return this.window.destroyed; }
    openDevTools() { ctx.channel.post('window.openDevTools', { windowId: this.window.id }); }
    closeDevTools() {}
    isDevToolsOpened() { return false; }
    reload() { this.window.leaveForReload(); ctx.channel.post('window.reload', { windowId: this.window.id }); }
    // Apps force-reload to recover from a dropped connection; without this the
    // recovery path itself throws and the app never reconnects.
    reloadIgnoringCache() {
      this.window.leaveForReload();
      ctx.channel.post('window.reloadIgnoringCache', { windowId: this.window.id });
    }
    // Zoom is WebKit's page size multiplier; Electron's "level" is its
    // base-1.2 logarithm.
    setZoomFactor(factor) {
      ctx.channel.post('window.setZoomFactor', { windowId: this.window.id, factor });
    }
    getZoomFactor() {
      return ctx.channel.callSync('window.getZoomFactor', { windowId: this.window.id }) || 1;
    }
    setZoomLevel(level) { this.setZoomFactor(Math.pow(1.2, level)); }
    getZoomLevel() { return Math.log(this.getZoomFactor()) / Math.log(1.2); }
    setVisualZoomLevelLimits() { return Promise.resolve(); }

    findInPage(text, options = {}) {
      const requestId = this.findRequestId = (this.findRequestId || 0) + 1;
      ctx.channel.call('window.findInPage', {
        windowId: this.window.id, text: String(text),
        backward: options.forward === false, matchCase: !!options.matchCase,
      }).catch((err) => {
        console.error('[main] findInPage failed:', err && err.message);
      }).then((result) => this.emit('found-in-page', {}, {
        requestId,
        activeMatchOrdinal: result && result.found ? 1 : 0,
        matches: result && result.found ? 1 : 0,
        selectionArea: {}, finalUpdate: true,
      }));
      return requestId;
    }
    stopFindInPage() { ctx.channel.post('window.stopFindInPage', { windowId: this.window.id }); }

    editingCommand(command) {
      ctx.channel.post('window.editingCommand', { windowId: this.window.id, command });
    }
    copy() { this.editingCommand('copy'); }
    cut() { this.editingCommand('cut'); }
    paste() { this.editingCommand('paste'); }
    pasteAndMatchStyle() { this.editingCommand('paste'); }
    delete() { this.editingCommand('delete'); }
    selectAll() { this.editingCommand('selectAll'); }
    undo() { this.editingCommand('undo'); }
    redo() { this.editingCommand('redo'); }
    unselect() { this.editingCommand('unselect'); }
    selectWord() { this.editingCommand('selectWord'); }
    replace(text) {
      return this.executeJavaScript(
        `document.execCommand('insertText', false, ${JSON.stringify(String(text))})`);
    }
    replaceMisspelling(text) { return this.replace(text); }

    capturePage(rect) {
      return ctx.channel.call('window.capturePage', { windowId: this.window.id, ...(rect || {}) })
        .then((result) => ctx.nativeImage.createFromBuffer(
          result && result.png ? Buffer.from(result.png, 'base64') : Buffer.alloc(0)));
    }
    printToPDF() {
      return ctx.channel.call('window.printToPDF', { windowId: this.window.id }).then((result) => {
        if (!result || !result.pdf) throw new Error('the page could not be rendered to PDF');
        return Buffer.from(result.pdf, 'base64');
      });
    }
    print(options = {}, callback) {
      ctx.channel.post('window.print', { windowId: this.window.id, silent: !!options.silent }, !options.silent);
      if (typeof callback === 'function') setImmediate(() => callback(true));
    }
    focus() { this.window.focus(); }
    // Reflects what the window was created with; apps read this back when
    // registering a newly created webContents.
    getLastWebPreferences() { return this.window.options.webPreferences || {}; }
    getWebPreferences() { return this.window.options.webPreferences || {}; }
    getType() { return 'window'; }
    getProcessId() { return process.pid; }
    getOSProcessId() { return process.pid; }
    // Assigned as a property by apps (webContents.userAgent = ...), and the
    // value has to reach the WebView: servers branch on the desktop UA.
    get userAgent() { return this._userAgent || ctx.userAgent || ''; }
    set userAgent(value) { this.setUserAgent(value); }
    getUserAgent() { return this.userAgent; }
    setUserAgent(value) {
      this._userAgent = String(value || '');
      ctx.channel.post('window.setUserAgent', {
        windowId: this.window.id, userAgent: this._userAgent });
    }
    isCrashed() { return false; }
    isWaitingForResponse() { return false; }
    isPainting() { return true; }
    isOffscreen() { return false; }
    isAudioMuted() { return false; }
    setAudioMuted() {}
    isCurrentlyAudible() { return !!this.window.audible; }
    setBackgroundThrottling() {}
    navigation(what) {
      return ctx.channel.callSync('window.navigation', { windowId: this.window.id, what });
    }
    canGoBack() { return !!this.navigation('canGoBack'); }
    canGoForward() { return !!this.navigation('canGoForward'); }
    goBack() { this.stepHistory('goBack'); }
    goForward() { this.stepHistory('goForward'); }
    // A step through history can restore a page rather than load it, so the
    // URL it moved to is taken from the answer.
    stepHistory(what) {
      const answer = this.navigation(what);
      if (!answer || !answer.ok) return false;         // there is no such step, and the page stays as it was
      this.window.leaveDocument();
      if (answer.url) {
        this.window.currentURL = answer.url;
        this.emit('did-navigate', {}, answer.url, 200, 'OK');
      }
      return true;
    }
    goToIndex(index) {
      this.window.leaveDocument();
      const answer = ctx.channel.callSync('window.goToIndex',
        { windowId: this.window.id, index });
      if (answer && answer.url) this.window.currentURL = answer.url;
    }
    goToOffset(offset) { if (offset < 0) this.goBack(); else if (offset > 0) this.goForward(); }
    stop() {
      this.window.leaveDocument();
      this.window.stopped = true;
      this.window.reloading = null;
      this.navigation('stop');
    }
    clearHistory() { this.navigation('clearHistory'); }
    getFrameRate() { return 60; }
    setFrameRate() {}
    getMediaSourceId() { return String(this.id); }
    inspectElement() {}
    inspectSharedWorker() {}
    inspectServiceWorker() {}
    getAllSharedWorkers() { return []; }
    // Inserted sheets are tagged with the key returned to the caller so that
    // removeInsertedCSS can take that one back out again.
    insertCSS(css) {
      const key = `inserted-css-${nextInsertedCSSKey++}`;
      return this.executeJavaScript(
        `(function(){var s=document.createElement('style');` +
        `s.setAttribute('data-electron-css', ${JSON.stringify(key)});` +
        `s.textContent=${JSON.stringify(String(css))};` +
        `(document.head||document.documentElement).appendChild(s);})()`).then(() => key);
    }
    removeInsertedCSS(key) {
      return this.executeJavaScript(
        `(function(){var s=document.querySelector('style[data-electron-css=' + ` +
        `${JSON.stringify(JSON.stringify(String(key)))} + ']');` +
        `if(s&&s.parentNode)s.parentNode.removeChild(s);})()`).then(() => undefined);
    }
    executeJavaScriptInIsolatedWorld(worldId, scripts) {
      const source = (scripts || []).map((entry) => entry.code).join('\n');
      return this.executeJavaScript(source);
    }
    getPrinters() { return ctx.channel.callSync('window.getPrinters', {}) || []; }
    getPrintersAsync() { return Promise.resolve(this.getPrinters()); }
    startDrag(item) {
      ctx.channel.post('window.startDrag', {
        windowId: this.window.id,
        files: item && (item.files || (item.file ? [item.file] : [])),
      });
    }
    downloadURL(url) {
      ctx.channel.post('download.start', { url: String(url), partition: this.partition || undefined });
    }
    // The page runs in this process, so what the app gets is the page being
    // torn down and loaded again, which is the state it is asking to reach.
    forcefullyCrashRenderer() {
      this.window.rendererInitialized = false;
      this.emit('render-process-gone', { reason: 'killed', exitCode: 0 });
      this.window.leaveForReload();
      ctx.channel.post('window.reloadRenderer', { windowId: this.window.id });
    }
    setIgnoreMenuShortcuts() {}
    setWindowOpenHandler(handler) { this.windowOpenHandler = handler || null; }
    // A stand-in for WebFrameMain. Apps read url/origin off this to decide
    // whether an IPC message can be trusted.
    get mainFrame() { return this.main.frame; }
    // number: 1 for a main frame. A document's frame is one object, since apps compare it: the main frame's is mainFrame until
    // another document is there, and after that it keeps what was last known of its own.
    newFrame(number) {
      const self = this;
      // document: its id (EHEngine.h); null until one is known, and '' if the engine couldn't tell
      const known = { document: null, url: null, origin: null, gone: false };
      const documentId = () => known.document || undefined;
      known.frame = {
        frameTreeNodeId: number === 1 ? 0 : number, routingId: number, processId: process.pid, osProcessId: process.pid,
        name: '', frames: [], framesInSubtree: [], parent: number === 1 ? null : self.mainFrame, visibilityState: 'visible',
        get url() { return known.url === null ? self.getURL() : known.url; },
        get origin() {
          if (known.origin) return known.origin;
          try { return new URL(known.frame.url).origin; } catch (err) { return ''; }
        },
        get top() { return number === 1 ? known.frame : self.mainFrame; },
        executeJavaScript: (code) => self.executeJavaScript(code, false, documentId()),
        send: (channel, ...args) => self.sendTo(documentId(), channel, args),
        postMessage: (channel, message) => self.sendTo(documentId(), channel, [message]),
        reload: () => self.reload(),
        isDestroyed: () => known.gone || self.isDestroyed(),
      };
      return known;
    }
    // The frame that a message is from. The main frame's document is the one that didNavigate named; any other has gone, or isn't
    // there yet. Before the first of them the page that speaks is taken for the one that is coming.
    frameOf(said) {
      const { documentId } = said;
      const key = said.isMainFrame ? documentId : `${documentId} ${said.frameId}`;
      let known = this.frames.get(key);
      if (!known) {
        if (!said.isMainFrame) known = this.newFrame(subframeNumber(said.frameId));
        else if (this.main.document === null) known = this.main;
        else known = Object.assign(this.newFrame(1), { gone: true });
        known.document = documentId;
        this.keepFrame(key, known);
      }
      // The engine's address can be empty where the page has one: NSURL doesn't take every address that WebKit does
      if (said.url || known.url === null) known.url = said.url;
      if (said.origin) known.origin = said.origin;
      return known.frame;
    }
    keepFrame(key, known) {
      this.frames.set(key, known);
      const { document } = this.main;
      for (const [old, { gone }] of this.frames) {     // the late ones of a page that has gone are few
        if (this.frames.size <= 64) break;
        if (old === key) continue;                       // a page that spoke early is marked so, and may come yet
        if (gone || (old !== document && !old.startsWith(`${document} `))) this.frames.delete(old);
      }
    }
    // Another document is there: documentId, which may have spoken already.
    documentCame(documentId, url) {
      if (!ctx.attributed) return;
      const { main } = this;
      if (documentId && main.document === documentId) { main.url = main.url || url; return; }
      const known = this.frames.get(documentId) || (main.document === null ? main : this.newFrame(1));
      if (known !== main) main.gone = true;
      this.main = Object.assign(known, { document: documentId || '', url: known.url || url, gone: false });
      if (documentId) this.keepFrame(documentId, known);
    }
    on(event, listener) {
      if (switches.debug) console.error(`[main] webContents.on(${event})`);
      if (!KNOWN_WEBCONTENTS_EVENTS.has(event)) compat.record('webContents.on', event);
      const result = super.on(event, listener);
      // Load events fire once. Apps that subscribe through a lazily-subscribed
      // stream can attach after the load already finished, and would then wait
      // forever, so a late subscriber is replayed the completed load.
      const { loadFinished, replays, document, provisional } = this.window;
      const over = event === 'dom-ready' ? !!document && document.parsed && !provisional : loadFinished;
      if (over && replays && REPLAYED_LOAD_EVENTS.has(event)) {
        // EventEmitter removes the last matching registration first. If that slot is
        // reused before delivery, only the new registration should hear this replay.
        const copies = () => this.rawListeners(event).filter(fn => fn === listener).length;
        const slot = copies();
        const replay = { event, listener, slot };
        this.#queuedReplays.add(replay);
        setImmediate(() => {
          this.#queuedReplays.delete(replay);
          // A listener registered just before reload must still be there for the next document.
          const w = this.window;
          if (w.destroyed || !w.replays || w.reloading || w.provisional || w.document !== document) return;
          if (copies() < slot) return;
          for (const later of this.#queuedReplays)
            if (later.event === event && later.listener === listener && later.slot === slot) return;
          try { listener.call(this, {}); } catch (err) { /* app handler */ }
        });
      }
      return result;
    }
    // EventEmitter aliases addListener to the base on, so a subclass override of
    // on() alone never sees subscriptions made through addListener.
    addListener(event, listener) { return this.on(event, listener); }
  }

  const REPLAYED_LOAD_EVENTS = new Set([
    'dom-ready', 'did-finish-load', 'did-stop-loading', 'did-frame-finish-load',
  ]);

  const KNOWN_WEBCONTENTS_EVENTS = new Set([
    'did-finish-load', 'did-fail-load', 'did-fail-provisional-load', 'dom-ready',
    'page-title-updated', 'new-window', 'will-navigate', 'will-redirect',
    'did-navigate', 'did-navigate-in-page', 'did-frame-navigate', 'did-start-loading',
    'did-stop-loading', 'did-frame-finish-load', 'destroyed', 'crashed',
    'render-process-gone', 'ipc-message', 'console-message', 'before-input-event',
    'context-menu', 'preload-error', 'unresponsive', 'responsive', 'close', 'will-prevent-unload',
    'enter-html-full-screen', 'leave-html-full-screen', 'found-in-page',
    'did-create-window', 'media-started-playing', 'media-paused', 'cursor-changed',
    'select-bluetooth-device', 'certificate-error', 'login', 'zoom-changed',
    'audio-state-changed', '-unresponsive', 'error',
  ]);

  const KNOWN_WINDOW_EVENTS = new Set([
    'ready-to-show', 'close', 'closed', 'focus', 'blur', 'show', 'hide',
    'resize', 'resized', 'move', 'moved', 'will-resize', 'will-move',
    'maximize', 'unmaximize', 'minimize', 'restore', 'restore-window',
    'enter-full-screen', 'leave-full-screen', 'enter-html-full-screen',
    'leave-html-full-screen', 'page-title-updated', 'unresponsive', 'responsive',
    'always-on-top-changed', 'app-command', 'session-end', 'swipe', 'rotate-gesture',
    'sheet-begin', 'sheet-end', 'new-window-for-tab', 'system-context-menu',
    '-content-protection-changed',
  ]);

  // What is made of a BrowserWindow without being one. An app has neither of these objects, so it can't give another kind.
  const browserView = { kind: 'browser-view' }, webContentsView = { kind: 'web-contents-view' };

  // Only a confirmation from the host supplies an already created window.
  const confirmed = Symbol('childCreated');
  const adoptChild = (made) => new BrowserWindow({ ...made.options, webPreferences: made.preferences }, confirmed, made);

  class BrowserWindow extends EventEmitter {
    constructor(options = {}, as, child) {
      super();
      this.setMaxListeners(0);
      this.id = as === confirmed ? child.windowId : reserveWindowId();
      this.options = options;
      this.destroyed = false;
      this.loadFinished = false;
      this.documentFinished = false;   // the same of the page that is there, which a load replaces only when its own has come
      this.documentURL = '';           // that page's
      this.replays = false;            // whether what the app asked for last is that page, so that a late listener may hear of it
      this.document = null;            // that page's load: {loadId, parsed, finished, ended, left}. ended: the engine has told its end;
                                       // left: the app has stopped or reloaded it, so what ends it isn't its own script
      this.provisional = null;         // the load that has started, and whose page or end hasn't come: {loadId}
      this.starts = 0;                 // how many such, of which only the last can still get a page
      this.wanted = null;              // where the page, or the app, asked to go since the last start
      this.stopped = false;            // by the app, since that start
      this.reloading = null;           // an object of its own for each reload that the app asked for and that hasn't started
      this.loading = false;            // did-start-loading has been sent, and did-stop-loading hasn't
      this.currentURL = '';
      this.currentTitle = options.title || '';
      this.alwaysOnTop = !!options.alwaysOnTop;
      this.contentProtected = false;
      this.audible = false;
      this.pendingEvals = new Map();
      this.settledEvals = new Map();
      this.loadSequence = 0;
      this.lastState = new Map();
      this.bounds = {
        x: typeof options.x === 'number' ? options.x : 0,
        y: typeof options.y === 'number' ? options.y : 0,
        width: options.width || 800,
        height: options.height || 600,
      };
      this.isView = as === browserView || as === webContentsView;
      let made, session;
      if (as === confirmed) {
        made = child;
      } else {
        const preferences = preferencesOf(options.webPreferences, ctx.storeOf);
        session = preferences.session;
        const wireOptions = serializeOptions(options);
        const creation = { kind: this.isView ? as.kind : 'browser-window', handlers: handlersNow(), ...preferences.said };
        if (switches.debug)
          console.error('[main] window.create options: ' + JSON.stringify(wireOptions));
        try { made = askHost(ctx.channel, 'window.create', { windowId: this.id, creation, options: wireOptions }); }
        catch (error) {
          ctx.channel.post('window.destroy', { windowId: this.id });     // one that was made after all, if its answer was late
          throw error;
        }
      }
      this.webContents = new WebContents(this, session, made.partition === 'persist:' ? '' : made.partition || '');
      const seeded = made && made.state && typeof made.state === 'object' ? made.state : {};
      this.windowState = {
        isVisible: !!seeded.isVisible,
        isFocused: !!seeded.isFocused,
        isMinimized: !!seeded.isMinimized,
        isMaximized: !!seeded.isMaximized,
        isFullScreen: !!seeded.isFullScreen,
      };
      ctx.applySessionSettings(this.webContents);
      windows.set(this.id, this);
      // Apps hang lifecycle registration off these app-level events; without
      // them a window is never registered and everything gated on its load
      // state waits forever.
      setImmediate(() => {
        if (!ctx.app) return;
        ctx.app.emit('web-contents-created', {}, this.webContents);
        ctx.app.emit('browser-window-created', {}, this);
      });
      // Electron fires ready-to-show once the first paint is ready; the closest
      // faithful point here is the end of the first load.
      // Responsiveness watchdog: the renderer heartbeats every two seconds.
      // A page that is loading does not beat at all — its script has not run
      // yet — and neither does one that has just been navigated away from, so
      // the watchdog only judges a page that has finished loading and has
      // beaten at least once since. Calling a busy load "stopped responding"
      // is worse than saying nothing: an app that puts a modal dialog up in
      // response blocks this process, which stops the beats it is waiting for.
      this.lastHeartbeat = Date.now();
      this.unresponsive = false;
      this.rendererInitialized = false;
      this.heartbeatWatch = setInterval(() => {
        if (this.destroyed || !this.rendererInitialized || !this.loadFinished) return;
        if (this.unresponsive) return;
        const silentFor = Date.now() - this.lastHeartbeat;
        if (silentFor <= UNRESPONSIVE_AFTER) return;
        this.unresponsive = true;
        const details = {
          visible: this.isVisible(),
          rendererInitialized: this.rendererInitialized,
          shouldIgnore: !this.isVisible(),
        };
        this.emit('unresponsive', details);
        this.webContents.emit('unresponsive', details);
        this.webContents.emit('-unresponsive', details);
      }, 2000);
      this.heartbeatWatch.unref();

      this.once('did-finish-load-internal', () => {
        if (switches.debug)
          console.error(`[main] emitting ready-to-show for window ${this.id}; listeners=${this.listenerCount('ready-to-show')}`);
        this.emit('ready-to-show');
      });
    }

    // Resolves when the load actually finishes. Apps sequence real work off this
    // — closing a hidden window once a file has been fetched, for instance — so
    // resolving straight away tears the page down before it has done anything.
    loadURL(address) {
      const url = String(address);
      if (this.destroyed) {
        // Electron's methods throw this; what an app awaits, and may not be watching, rejects
        const gone = Promise.reject(new TypeError('Object has been destroyed'));
        gone.catch(() => {});
        return gone;
      }
      // A load still waiting when another one starts has been abandoned; a place in the page that is there only stops it.
      if (this.documentURL && url.includes('#') && withoutFragment(url) === withoutFragment(this.documentURL)) this.abandonLoad();
      else this.settleLoad(loadError('ERR_ABORTED', -3, url));
      this.replays = false;
      this.reloading = null;
      this.currentURL = url;
      this.loadFinished = false;
      const loadId = ++this.loadSequence;
      ctx.channel.post('window.loadURL', { windowId: this.id, url, loadId });
      const promise = new Promise((resolve, reject) => {
        this.pendingLoad = { resolve, reject, url, loadId };
      });
      promise.catch(() => {});   // as Electron does: an app that ignores the promise has no unhandled rejection
      return promise;
    }
    // Whether an event is the end of the load that the promise waits for. Without a number, it is taken to be.
    endsPendingLoad(p) {
      return !!this.pendingLoad && (!p || p.loadId === undefined || p.loadId === this.pendingLoad.loadId);
    }
    leaveDocument() { if (this.document && !this.document.finished) this.document.left = true; }
    leaveForReload() {
      this.leaveDocument();
      // The engine ends what is under way first, and then tells of the reload's start
      this.reloading = this.documentURL ? {} : null;
      if (this.pendingLoad) this.settleLoad(loadError('ERR_ABORTED', -3, this.documentURL || this.pendingLoad.url));
    }
    // spec: Electron 28.3.3 and 44.12.2 (run 52016099374, moves-on): once, and only for a document whose parsing ended
    parsed() {
      const { document } = this;
      if (!document || document.parsed) return;
      document.parsed = true;
      if (this.endsPendingLoad(document) || !this.pendingLoad) this.replays = true;
      this.webContents.emit('dom-ready');
    }
    // The page that is there is done, as far as the app can tell.
    finishDocument() {
      this.document.finished = this.documentFinished = this.loadFinished = this.replays = true;
      this.documentURL = this.currentURL;
      const { webContents } = this;
      if (this.endsPendingLoad(this.document)) this.settleLoad();
      if (!tellsOfParsing) this.parsed();
      webContents.emit('did-frame-finish-load', {}, true);
      webContents.emit('did-finish-load');
      this.emit('did-finish-load-internal');
    }
    startLoading() {
      if (this.loading) return;
      this.loading = true;
      this.webContents.emit('did-start-loading');
    }
    // Electron tells of one start and one stop, however many loads replaced each other in between.
    stopLoading() {
      if (!this.loading || this.provisional || this.pendingLoad) return;
      const { reloading } = this;
      if (reloading) {
        setTimeout(() => {
          if (this.reloading !== reloading || this.destroyed) return;
          this.reloading = null;         // it never started
          this.stopLoading();
        }, CUT_LOAD_WAITS);
        return;
      }
      this.loading = false;
      this.webContents.emit('did-stop-loading');
    }
    // The window is gone, and the host tells no more of its load.
    abandonLoad() {
      if (this.pendingLoad) this.settleLoad(loadError('ERR_FAILED', -2, this.pendingLoad.url));
    }
    settleLoad(error) {
      const load = this.pendingLoad;
      if (!load) return;
      this.pendingLoad = null;
      if (error) load.reject(error);
      else load.resolve();
    }
    loadFile(file) { return this.loadURL('file://' + file); }
    show() {
      if (this.destroyed || this.isView) return;
      const changed = !this.windowState.isVisible;
      this.windowState.isVisible = true;
      ctx.channel.post('window.show', { windowId: this.id });
      if (changed) this.emit('show');
    }
    showInactive() { this.show(); }
    hide() {
      if (this.destroyed || this.isView) return;
      const wasFocused = this.windowState.isFocused;
      const wasVisible = this.windowState.isVisible;
      this.windowState.isFocused = false;
      this.windowState.isVisible = false;
      ctx.channel.post('window.hide', { windowId: this.id });
      if (wasFocused) this.emit('blur');
      if (wasVisible) this.emit('hide');
    }
    // The app is asked first, and the page only if the app lets it (EHWindow.m closeAfterPage). A listener that closes again and then
    // prevents has let it by the inner one, as in Electron (read, native_window.cc NotifyWindowCloseButtonClicked).
    // spec: Electron 28.3.3 and 44.12.2 (run 52016099374, unloads): close, then the page's beforeunload, destroyed, closed
    close() {
      if (this.destroyed) return;
      const closes = lets(this, 'close');
      if (this.destroyed) return;      // by a listener
      if (closes) ctx.channel.post('window.close', { windowId: this.id });
      else ctx.windowStays();
    }
    // Neither the app nor the page is asked. The page's end is told a turn later here: UNVERIFIED, read in v28.3.3's and v44.12.2's
    // electron_api_browser_window.cc, whose ~BrowserWindow comes after the event and only then destroys the page
    destroy() {
      if (this.destroyed) return;
      ctx.channel.post('window.destroy', { windowId: this.id });
      this.leave();
      untold.add(this.webContents);
      setImmediate(tellDestroyed, this.webContents);
      lets(this, 'closed');
      if (!this.isView) ctx.windowClosed(this);
    }
    leave() {
      this.destroyed = true;
      clearInterval(this.heartbeatWatch);
      windows.delete(this.id);
      this.abandonLoad();
    }
    focus() { this.show(); }
    blur() { this.command('blur'); }
    // Window state is read from the real NSWindow rather than remembered here.
    // The main thread can be busy long enough for the query to give up, though,
    // and the last answer it gave is far closer to the truth than nothing.
    state(what) {
      if (this.destroyed) return false;
      const answer = ctx.channel.callSync('window.state', { windowId: this.id, what });
      if (answer === null || answer === undefined) return this.lastState.get(what);
      this.lastState.set(what, answer);
      return answer;
    }
    command(what, extra) {
      ctx.channel.post('window.command', { windowId: this.id, what, ...(extra || {}) });
    }
    // Called when the page starts or stops producing sound.
    noteAudioState(audible) {
      if (audible === this.audible) return;
      this.audible = audible;
      this.webContents.emit('audio-state-changed', { audible });
      this.webContents.emit(audible ? 'media-started-playing' : 'media-paused');
    }
    // A promise returned by executeJavaScript, waiting on the page. A promise
    // that is already settled reports back from inside the evaluation itself,
    // so the answer can arrive before there is anything here waiting for it.
    awaitEval(id) {
      if (this.settledEvals.has(id)) {
        const result = this.settledEvals.get(id);
        this.settledEvals.delete(id);
        return result.e !== undefined
          ? Promise.reject(new Error(result.e))
          : Promise.resolve(result.v);
      }
      return new Promise((resolve, reject) => {
        this.pendingEvals.set(id, { resolve, reject });
      });
    }
    noteEvalSettled(payload) {
      if (!payload) return;
      const entry = this.pendingEvals.get(payload.id);
      if (!entry) {
        this.settledEvals.set(payload.id, payload.result || {});
        return;
      }
      this.pendingEvals.delete(payload.id);
      if (payload.result && payload.result.e !== undefined)
        entry.reject(new Error(payload.result.e));
      else entry.resolve(payload.result ? payload.result.v : undefined);
    }
    noteHeartbeat() {
      this.lastHeartbeat = Date.now();
      this.rendererInitialized = true;
      if (!this.unresponsive) return;
      this.unresponsive = false;
      this.emit('responsive');
      this.webContents.emit('responsive');
    }
    isDestroyed() { return this.destroyed; }
    isVisible() { return !this.destroyed && !!this.windowState.isVisible; }
    isFocused() { return !this.destroyed && !!this.windowState.isFocused; }
    isMinimized() { return !this.destroyed && !!this.windowState.isMinimized; }
    isMaximized() { return !this.destroyed && !!this.windowState.isMaximized; }
    isFullScreen() { return !this.destroyed && !!this.windowState.isFullScreen; }
    isDocumentEdited() { return !!this.state('isDocumentEdited'); }
    isAlwaysOnTop() { return !!this.state('isAlwaysOnTop'); }
    getOpacity() { return this.state('getOpacity') || 1; }
    setTitle(title) {
      this.currentTitle = title;
      ctx.channel.post('window.setTitle', { windowId: this.id, title });
    }
    getTitle() { return this.currentTitle; }
    // Geometry. The host reports the real frame as the window moves and resizes;
    // until then these reflect the requested options. Apps read these during
    // startup (display telemetry, restoring saved bounds), so a missing one
    // throws in the middle of their boot sequence rather than degrading.
    getBounds() {
      const bounds = this.state('getBounds');
      if (bounds && typeof bounds.width === 'number') {
        Object.assign(this.bounds, bounds);
        return { ...bounds };
      }
      return { ...this.bounds };
    }
    getContentBounds() {
      const bounds = this.state('getContentBounds');
      return bounds && typeof bounds.width === 'number' ? { ...bounds } : { ...this.bounds };
    }
    getNormalBounds() { return this.getBounds(); }
    getSize() {
      const bounds = this.getBounds();
      return [bounds.width, bounds.height];
    }
    getContentSize() {
      const bounds = this.getContentBounds();
      return [bounds.width, bounds.height];
    }
    getPosition() {
      const bounds = this.getBounds();
      return [bounds.x, bounds.y];
    }
    getContentPosition() {
      const bounds = this.getContentBounds();
      return [bounds.x, bounds.y];
    }
    getMinimumSize() {
      const size = this.state('getMinimumSize') || {};
      return [size.width || 0, size.height || 0];
    }
    getMaximumSize() {
      const size = this.state('getMaximumSize') || {};
      return [size.width || 0, size.height || 0];
    }
    // Bounds are the window's own rectangle; the content rectangle is the part
    // the page occupies, and the two differ by the title bar.
    setBounds(bounds) {
      Object.assign(this.bounds, bounds || {});
      ctx.channel.post('window.setBounds',
        { windowId: this.id, ...(bounds || {}), content: false });
    }
    setContentBounds(bounds) {
      ctx.channel.post('window.setBounds',
        { windowId: this.id, ...(bounds || {}), content: true });
    }
    setSize(width, height) { this.setBounds({ width, height }); }
    setContentSize(width, height) { this.setContentBounds({ width, height }); }
    setPosition(x, y) { this.setBounds({ x, y }); }
    setMinimumSize(width, height) {
      this.options.minWidth = width; this.options.minHeight = height;
      this.command('setMinimumSize', { width, height });
    }
    setMaximumSize(width, height) {
      this.options.maxWidth = width; this.options.maxHeight = height;
      this.command('setMaximumSize', { width, height });
    }
    setResizable(flag) { this.command('setResizable', { flag: !!flag }); }
    isResizable() { return !!this.state('isResizable'); }
    setMovable(flag) { this.command('setMovable', { flag: !!flag }); }
    isMovable() { return !!this.state('isMovable'); }
    isNormal() { return !this.isMaximized() && !this.isMinimized() && !this.isFullScreen(); }
    center() { this.command('center'); }
    setAspectRatio(ratio) { this.command('setAspectRatio', { value: ratio }); }
    setOpacity(value) { this.command('setOpacity', { value }); }
    setBackgroundColor(color) {
      ctx.channel.post('window.setBackgroundColor', { windowId: this.id, color: String(color) });
    }
    setSkipTaskbar(flag) { this.command('setSkipTaskbar', { flag: !!flag }); }
    // No Mac running this OS has the hardware, so the bar is kept and reported
    // back rather than displayed.
    setTouchBar(touchBar) { this.touchBar = touchBar || null; }
    getTouchBar() { return this.touchBar || null; }
    setRepresentedFilename(path) { this.command('setRepresentedFilename', { value: String(path) }); }
    getRepresentedFilename() { return this.representedFilename || ''; }
    setDocumentEdited(flag) { this.command('setDocumentEdited', { flag: !!flag }); }
    setTitleBarOverlay() {}
    setWindowButtonVisibility() {}
    setTrafficLightPosition() {}
    setIcon() {}
    setOverlayIcon() {}
    setProgressBar() {}
    setAutoHideMenuBar() {}
    isMenuBarAutoHide() { return false; }
    setMenu() {}
    removeMenu() {}
    setParentWindow() {}
    getParentWindow() { return null; }
    getChildWindows() { return []; }
    setEnabled() {}
    isEnabled() { return true; }
    getMediaSourceId() { return String(this.id); }
    getNativeWindowHandle() { return Buffer.alloc(8); }
    maximize() { ctx.channel.post('window.maximize', { windowId: this.id }); }
    unmaximize() { this.command('unmaximize'); }
    minimize() { ctx.channel.post('window.minimize', { windowId: this.id }); }
    restore() { this.command('restore'); }
    setFullScreen(flag) { this.command('setFullScreen', { flag: !!flag }); }
    setFullScreenable(flag) { this.command('setFullScreenable', { flag: !!flag }); }
    isFullScreenable() { return !!this.state('isFullScreenable'); }
    setSimpleFullScreen(flag) { this.setFullScreen(flag); }
    isSimpleFullScreen() { return this.isFullScreen(); }
    setMenuBarVisibility() { /* the menu bar is system-owned on this platform */ }
    isMenuBarVisible() { return true; }
    setVisibleOnAllWorkspaces(flag) { this.command('setVisibleOnAllWorkspaces', { flag: !!flag }); }
    flashFrame(flag) { if (flag) this.command('flashFrame'); }
    moveTop() { this.command('moveTop'); }
    moveAbove() { this.command('moveTop'); }
    setAlwaysOnTop(flag) {
      this.alwaysOnTop = !!flag;
      ctx.channel.post('window.setAlwaysOnTop', { windowId: this.id, flag: !!flag });
    }
    isAlwaysOnTop() { return !!this.alwaysOnTop; }
    setContentProtection(flag) {
      const next = !!flag;
      if (next === this.contentProtected) return;
      this.contentProtected = next;
      this.emit('-content-protection-changed', next);
      this.webContents.emit('-content-protection-changed', next);
    }
    isContentProtected() { return !!this.contentProtected; }
    isMovable() { return true; }
    isClosable() { return true; }
    isMinimizable() { return true; }
    isMaximizable() { return true; }
    isKiosk() { return false; }
    setKiosk() {}
    isModal() { return false; }
    isFocusable() { return true; }
    setFocusable() {}
    isTabbedWindow() { return false; }
    setVibrancy(type) {
      this.vibrancy = type || null;
      ctx.channel.post('window.setVibrancy', { windowId: this.id, type: type || '' });
    }
    setBackgroundMaterial(material) { this.setVibrancy(material === 'none' ? null : material); }
    on(event, listener) {
      if (switches.debug) console.error(`[main] BrowserWindow.on(${event})`);
      if (!KNOWN_WINDOW_EVENTS.has(event) && !event.endsWith('-internal'))
        compat.record('BrowserWindow.on', event);
      return super.on(event, listener);
    }
    once(event, listener) {
      if (switches.debug) console.error(`[main] BrowserWindow.once(${event})`);
      return super.once(event, listener);
    }
    static getAllWindows() { return [...windows.values()]; }
    static fromId(id) {
      // Apps look windows up by id from their own state and quietly do nothing
      // when the lookup misses, so a mismatch here is invisible without this.
      const found = windows.get(id) || windows.get(Number(id)) || null;
      if (switches.debug)
        console.error(`[main] BrowserWindow.fromId(${JSON.stringify(id)}) -> ${
          found ? 'window ' + found.id : 'NULL'} (known: ${[...windows.keys()].join(',')})`);
      return found;
    }
    static fromWebContents(wc) {
      const found = wc && wc.window ? wc.window : null;
      if (switches.debug)
        console.error(`[main] BrowserWindow.fromWebContents(${wc && wc.id}) -> ${found ? found.id : 'NULL'}`);
      return found;
    }
    static getFocusedWindow() { return windows.values().next().value || null; }
  }

  // Whether the app has each kind of handler, in any window or session, now.
  // spec: electron/content/grammar.md "Handlers" -- the events and functions that count
  function handlersNow() {
    const contents = [...windows.values()].map((window) => window.webContents);
    const listens = (names) => contents.some((one) => names.some((name) => one.listenerCount(name) > 0));
    return {
      navigation: listens(['will-navigate', 'will-frame-navigate', 'will-redirect']),
      permission: !!ctx.permissionHandlers && ctx.permissionHandlers.size > 0,
      window_open: listens(['new-window']) || contents.some((one) => !!one.windowOpenHandler),
    };
  }

  // Only JSON-safe option keys cross the wire; the host reads what it supports. webPreferences cross in the creation.
  function serializeOptions(options) {
    const out = {};
    for (const key of Object.keys(options)) {
      if (key === 'webPreferences') continue;
      const value = options[key];
      if (['string', 'number', 'boolean'].includes(typeof value)) out[key] = value;
    }
    return out;
  }

  // A failure that isn't a cancellation, as the promise's error and as the event's first two arguments.
  function failureOf(p, url) {
    const [name, number] = FAILURES.get(p.errorCode) || [];
    if (name) return { error: loadError(name, number, url), told: [number, name] };
    const { errorCode, errorDescription } = p;
    return {
      error: Object.assign(new Error(errorDescription || 'load failed'), { errno: errorCode, code: errorCode, url }),
      told: [errorCode, errorDescription],
    };
  }

  // Whether the beforeunload of the page that is there ended a numbered load. The engine doesn't say so (EHEngine.h): it is taken for that
  // if the load never started, and nobody stopped or replaced it. Another load that is refused before its start looks the same.
  const stoppedByPage = (started, url) => !started && !/^javascript:/i.test(url);

  // Host events are routed to the matching window instance.
  const routes = {
    'window.didFinishLoad': (w, p) => {
      const { loadId } = p;
      // Only the load the promise was made for settles it; a load that came
      // before can still be finishing while a newer one is under way.
      if (!w.document || w.document.loadId !== loadId) w.document = { loadId, parsed: !!w.document && !w.document.ended && w.document.parsed };
      if (w.provisional && (w.provisional.loadId === loadId || loadId === undefined)) w.provisional = null;
      if (p.url) w.currentURL = p.url;
      if (switches.debug) {
        console.error(`[main] didFinishLoad w=${w.id} listeners: dom-ready=${
          w.webContents.listenerCount('dom-ready')} did-finish-load=${
          w.webContents.listenerCount('did-finish-load')} did-frame-finish-load=${
          w.webContents.listenerCount('did-frame-finish-load')} did-navigate=${
          w.webContents.listenerCount('did-navigate')}`);
      }
      w.document.ended = true;
      w.starts = 0;
      w.finishDocument();
      w.stopLoading();
    },
    'window.didNavigate': (w, p) => {
      w.currentURL = p.url;
      w.documentURL = p.url;
      w.documentFinished = false;
      w.document = { loadId: w.provisional ? w.provisional.loadId : 0 };
      w.provisional = null;
      w.starts = 0;
      w.webContents.documentCame(p.documentId, p.url);
      // The status is the server's where it is known; its text is that status's usual one, since the engine doesn't tell the server's
      const { status = 200 } = p, text = STATUS_CODES[status] || '';
      w.webContents.emit('did-frame-navigate', {}, p.url, status, text, true, 0);
      w.webContents.emit('did-navigate', {}, p.url, status, text);
    },
    'window.domReady': (w) => { tellsOfParsing = true; w.parsed(); },
    'window.didNavigateInPage': (w, p) => {
      w.currentURL = p.url;
      w.documentURL = p.url;
      w.wanted = null;
      if (w.webContents.main.url !== null) w.webContents.main.url = p.url;
      // Only a load of the app's has a number here; the page's own steps settle nothing.
      const its = p.loadId !== undefined && w.endsPendingLoad(p);
      if (its) w.startLoading();
      if (its) w.loadFinished = w.documentFinished;
      if (its) w.settleLoad();
      w.webContents.emit('did-navigate-in-page', {}, p.url, true, 0);
      if (its) w.stopLoading();
    },
    'window.willNavigate': (w, p) => {
      w.wanted = p.url;
      if (w.pendingLoad && w.pendingLoad.cut) w.settleLoad(loadError('ERR_ABORTED', -3, p.url));
      w.webContents.emit('will-navigate', { preventDefault: () => {} }, p.url);
    },
    'window.willRedirect': (w, p) => {
      w.wanted = null;      // the engine asked about the address that the same load goes on to
      w.webContents.emit('will-redirect', { preventDefault: () => {} }, p.url);
    },
    'window.didStartLoading': (w, p) => {
      const loadId = p.loadId || 0;
      // The page's own script or link moves on, and its end is still to come
      if (w.document && !loadId) {
        w.document.next = w.wanted;
        // One of the page's own has no number to know its end by, and may have none (EHEngine.h)
        if (!w.document.loadId) w.document.ended = true;
      }
      // Or it does so in place of a load whose page never came
      const { pendingLoad } = w;
      if (pendingLoad && !loadId && w.provisional && w.provisional.loadId === pendingLoad.loadId)
        w.settleLoad(loadError('ERR_ABORTED', -3, w.wanted || w.documentURL));
      w.provisional = { loadId };
      if (!loadId) w.reloading = null;
      w.wanted = null;
      w.stopped = false;
      // The page that was beating is on its way out and the next one has not
      // run yet, so there is nothing to judge until it has loaded and beaten.
      w.rendererInitialized = false;
      w.loadFinished = false;
      w.starts++;
      w.lastHeartbeat = Date.now();
      w.startLoading();
    },
    'window.didFailLoad': (w, p) => {
      const { document, webContents } = w;
      const { loadId, errorCode } = p;
      const url = p.url || w.currentURL;
      const its = w.endsPendingLoad(p);
      const settle = (error) => { if (its) w.settleLoad(error); };
      const tell = (...failure) => webContents.emit('did-fail-load', {}, ...failure, true);
      const backToDocument = () => { if (its && w.documentFinished) w.currentURL = w.documentURL; };

      if (errorCode === INVALID) {        // it never started
        settle(loadError('ERR_INVALID_URL', -300, ''));
        backToDocument();
        if (!w.pendingLoad && !w.provisional) w.loadFinished = w.documentFinished;
        tell(-300, 'ERR_INVALID_URL', '');
        return;
      }
      const cancelled = CANCELLED.has(errorCode);
      // A cancellation without a number belongs to a load nobody is waiting on
      // any more: the one that was abandoned has already been told.
      if (cancelled && loadId === undefined) return;

      // The page that is there, cut short. By a cancellation if both it and the next load could be meant: WebKit ends the page's first
      if (document && !document.ended && document.loadId === loadId && (cancelled || !w.provisional)) {
        document.ended = true;
        // Its own script or link moves on before it was finished: WebKit1 ends one that has nothing outstanding as finished
        // (engine_webkit1.m page_goes_elsewhere). Electron rejects for an image, an async script or a frame, and resolves for an
        // ordinary script or an XHR (run 52016099374, moves-on); which it is the engine doesn't tell.
        const next = !document.left && (document.next || w.wanted);
        if (cancelled) {
          settle(next ? loadError('ERR_ABORTED', -3, next) : loadError('', -3, url));
          tell(-3, '', url);
          if (next) return;               // whose start comes, if it hasn't
        } else {
          const { error, told } = failureOf(p, url);
          settle(error);
          tell(...told, url);
        }
        w.stopLoading();
        return;
      }

      const started = !!w.provisional && w.provisional.loadId === loadId;
      // One whose page never came: of two in a row the end can be the first one's
      if (w.starts > 1 && !loadId) w.starts--;
      else if (w.provisional && (w.provisional.loadId === loadId || loadId === undefined)) { w.provisional = null; w.starts = 0; }
      if (cancelled) {
        // By the page's going elsewhere, or else by stop() or a refusal. WebKit1 ends the load before it asks where the page goes
        // (engine_webkit1.m page_goes_elsewhere), so that may be the next thing to come.
        if (w.wanted && w.wanted !== url) {
          settle(loadError('ERR_ABORTED', -3, w.wanted));
          // Its start comes next; a place in the page has none
          if (withoutFragment(w.wanted) !== withoutFragment(w.documentURL)) return;
        } else if (its && w.documentURL && !w.stopped) {
          const load = w.pendingLoad;
          load.cut = true;
          const stays = stoppedByPage(started, url) && tellsOfStaying();
          setTimeout(() => {
            if (w.pendingLoad !== load) return;
            settle(stays ? loadError('ERR_ABORTED', -3, url) : loadError('ERR_FAILED', -2, url));
            backToDocument();
            if (stays) tell(-3, 'ERR_ABORTED', url);
            if (!w.provisional) w.loadFinished = w.documentFinished;
            w.stopLoading();
          }, CUT_LOAD_WAITS);
          return;
        } else settle(loadError('ERR_FAILED', -2, url));
        backToDocument();
      } else {
        const { error, told } = failureOf(p, url);
        settle(error);
        webContents.emit('did-fail-provisional-load', {}, ...told, url, true);
        tell(...told, url);
        // Electron then shows a page of its own that says so
        if (!w.pendingLoad) webContents.emit('did-finish-load');
      }
      if (!w.pendingLoad && !w.provisional) w.loadFinished = w.documentFinished;
      w.stopLoading();
    },
    'window.pageTitleUpdated': (w, p) => {
      w.currentTitle = p.title;
      w.emit('page-title-updated', {}, p.title);
      w.webContents.emit('page-title-updated', {}, p.title);
    },
    'window.close': (w) => w.close(),        // a person asks for it
    'window.stays': () => ctx.windowStays(),     // its page does
    // spec: the same run and case, unloads: preventDefault lets the page be left. An app that hasn't answered keeps it
    'window.pagePreventsUnload': (w, { requestId }) => {
      const { reloading } = w;
      const leaves = !lets(w.webContents, 'will-prevent-unload');
      if (w.rendererInitialized) w.noteHeartbeat();     // it stood still while the app decided: that silence isn't the page's
      if (!leaves) {
        w.wanted = null;
        // An idle reload that stays has no stopLoading to clear its marker.
        if (!w.loading && w.reloading === reloading) w.reloading = null;
      }
      ctx.channel.post('window.answerUnload', { windowId: w.id, requestId, leaves });
    },
    'window.asksPermission': (w, { requestId, permission, url, isMainFrame }) => {
      ctx.decidePermission(w.webContents, permission, { requestingUrl: url, isMainFrame }, (allow) =>
        ctx.channel.post('window.answerPermission', { windowId: w.id, requestId, allow }));
    },
    'window.closed': (w) => {
      w.leave();
      lets(w.webContents, 'destroyed');
      lets(w, 'closed');
      if (!w.isView) ctx.windowClosed(w);
    },
    'window.show': (w) => {
      if (w.isView) return;
      const changed = !w.windowState.isVisible;
      w.windowState.isVisible = true;
      if (changed) w.emit('show');
    },
    'window.hide': (w) => {
      if (w.isView) return;
      const wasFocused = w.windowState.isFocused;
      const wasVisible = w.windowState.isVisible;
      w.windowState.isFocused = false;
      w.windowState.isVisible = false;
      if (wasFocused) w.emit('blur');
      if (wasVisible) w.emit('hide');
    },
    'window.focus': (w) => { w.windowState.isFocused = true; w.emit('focus'); },
    'window.enterFullScreen': (w) => {
      w.windowState.isFullScreen = true;
      w.emit('enter-full-screen');
      w.webContents.emit('enter-html-full-screen');
    },
    'window.leaveFullScreen': (w) => {
      w.windowState.isFullScreen = false;
      w.emit('leave-full-screen');
      w.webContents.emit('leave-html-full-screen');
    },
    'window.minimize': (w) => {
      const wasFocused = w.windowState.isFocused;
      w.windowState.isFocused = false;
      w.windowState.isMinimized = true;
      if (wasFocused) w.emit('blur');
      w.emit('minimize');
    },
    'window.restore': (w) => { w.windowState.isMinimized = false; w.emit('restore'); },
    'window.maximize': (w) => { w.windowState.isMaximized = true; w.emit('maximize'); },
    'window.unmaximize': (w) => { w.windowState.isMaximized = false; w.emit('unmaximize'); },
    'window.move': (w, p) => {
      if (typeof p.x === 'number') w.bounds.x = p.x;
      if (typeof p.y === 'number') w.bounds.y = p.y;
      w.emit('move');
      w.emit('moved');
    },
    'window.preloadError': (w, p) => w.webContents.emit('preload-error', {},
      p.preloadPath || '', new Error(p.error || 'preload failed')),
    'window.contextMenu': (w, p) => w.webContents.emit('context-menu', {}, {
      x: p.x || 0, y: p.y || 0,
      linkURL: p.linkURL || '', srcURL: p.srcURL || '',
      selectionText: p.selectionText || '', isEditable: !!p.isEditable,
      pageURL: w.currentURL, frameURL: w.currentURL,
      mediaType: p.srcURL ? 'image' : 'none',
      editFlags: { canCut: !!p.isEditable, canCopy: !!p.selectionText,
                   canPaste: !!p.isEditable, canSelectAll: true },
    }),
    'window.blur': (w) => { w.windowState.isFocused = false; w.emit('blur'); },
    'window.resize': (w, p) => {
      if (typeof p.width === 'number') w.bounds.width = p.width;
      if (typeof p.height === 'number') w.bounds.height = p.height;
      if (typeof p.x === 'number') w.bounds.x = p.x;
      if (typeof p.y === 'number') w.bounds.y = p.y;
      if (typeof p.isMaximized === 'boolean') w.windowState.isMaximized = p.isMaximized;
      w.emit('resize');
    },
    'window.move': (w, p) => {
      if (typeof p.x === 'number') w.bounds.x = p.x;
      if (typeof p.y === 'number') w.bounds.y = p.y;
      w.emit('move');
    },
  };

  ctx.channel.on('event', (name, payload) => {
    const route = routes[name];
    if (!route) return;
    const window = windows.get(payload.windowId);
    if (window) route(window, payload);
  });

  // A web view that lives inside another window rather than owning one. It is
  // backed by the same window object as any other page — the host keeps its
  // web view parented to the host window's content view instead of its own.
  class BrowserView extends EventEmitter {
    constructor(options, as) {
      super();
      const { webPreferences, ...others } = options || {};
      this.window = new BrowserWindow({ ...others, webPreferences, show: false }, as === webContentsView ? as : browserView);
      this.webContents = this.window.webContents;
      this.id = this.window.id;
      this.hostWindow = null;
    }
    setBounds(bounds) {
      this.viewBounds = { ...bounds };
      ctx.channel.post('view.setBounds', { windowId: this.id, ...bounds });
    }
    getBounds() {
      return ctx.channel.callSync('view.getBounds', { windowId: this.id }) ||
        this.viewBounds || { x: 0, y: 0, width: 0, height: 0 };
    }
    setAutoResize(options = {}) {
      ctx.channel.post('view.setAutoResize', {
        windowId: this.id,
        width: !!options.width, height: !!options.height,
        horizontal: !!options.horizontal, vertical: !!options.vertical,
      });
    }
    setBackgroundColor(color) { this.window.setBackgroundColor(color); }
    destroy() { this.window.destroy(); }
    isDestroyed() { return this.window.isDestroyed(); }
  }

  // The current name for the same thing, with the view kept separate from the
  // window that shows it.
  class WebContentsView extends BrowserView {
    constructor(options) {
      const { webPreferences } = options || {};
      super({ webPreferences }, webContentsView);
    }
  }

  Object.assign(BrowserWindow.prototype, {
    addBrowserView(view) {
      if (!view) return;
      if (!this.browserViews) this.browserViews = [];
      if (this.browserViews.includes(view)) return;
      this.browserViews.push(view);
      view.hostWindow = this;
      ctx.channel.post('view.addToWindow', { windowId: this.id, viewId: view.id });
      if (view.viewBounds) view.setBounds(view.viewBounds);
    },
    removeBrowserView(view) {
      if (!view || !this.browserViews) return;
      this.browserViews = this.browserViews.filter((entry) => entry !== view);
      view.hostWindow = null;
      ctx.channel.post('view.removeFromWindow', { windowId: view.id });
    },
    setBrowserView(view) {
      for (const existing of this.browserViews || []) this.removeBrowserView(existing);
      if (view) this.addBrowserView(view);
    },
    getBrowserView() { return (this.browserViews || [])[0] || null; },
    getBrowserViews() { return [...(this.browserViews || [])]; },
  });

  // The window's own view tree, which is how WebContentsView is attached.
  Object.defineProperty(BrowserWindow.prototype, 'contentView', {
    configurable: true,
    get() {
      if (!this._contentView) {
        const window = this;
        this._contentView = {
          children: [],
          addChildView(view) {
            window.addBrowserView(view);
            this.children.push(view);
          },
          removeChildView(view) {
            window.removeBrowserView(view);
            this.children = this.children.filter((entry) => entry !== view);
          },
          getBounds: () => window.getContentBounds(),
        };
      }
      return this._contentView;
    },
  });

  traceMethods(BrowserWindow.prototype, 'BrowserWindow');
  traceMethods(WebContents.prototype, 'webContents');

  return { BrowserWindow, BrowserView, WebContentsView, windows, handlersNow, reserveWindowId, adoptChild };
}

module.exports = { createBrowserWindow };
