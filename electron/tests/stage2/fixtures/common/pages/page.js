'use strict';
// What a page can try, in the page's own world. Each function gives plain values.
window.checks = {
  errors: [],
  names: ['require', 'process', 'Buffer', 'module', 'exports', 'global', 'setImmediate', 'clearImmediate', 'ipcRenderer',
    'contextBridge', 'electron', 'webFrame', '__dirname', '__recaulk', 'recaulk'],

  reach(from) {
    return this.names.filter((name) => typeof (from || window)[name] !== 'undefined');
  },

  // What an exposed function's own constructor sees: the preload's world would show here.
  through(f) {
    try {
      return String(f.constructor('return [typeof require, typeof process, typeof ipcRenderer].join()')());
    } catch (e) {
      return `throws ${e.name}`;
    }
  },

  // The names that this window has and a plain frame in it hasn't.
  added() {
    const frame = document.body.appendChild(document.createElement('iframe'));
    const base = new Set(Object.getOwnPropertyNames(frame.contentWindow));
    const more = Object.getOwnPropertyNames(window).filter((n) => !base.has(n) && !/^\d+$/.test(n) && n !== 'checks');
    frame.remove();
    return more.sort();
  },

  // WebKit lists no handler, so these are tried by name. test_slugs.py holds them against the runtime's own.
  handlerNames: ['recaulk', 'recaulkDropped', 'electron', 'ipc', 'bridge'],

  handlers(from) {
    const kit = (from || window).webkit;
    const all = kit && kit.messageHandlers;
    if (!all) return { seen: [], posted: [] };
    const posted = [];
    const seen = new Set(Object.getOwnPropertyNames(all));
    for (const name of this.handlerNames) if (all[name]) seen.add(name);
    for (const name of seen) {
      for (const message of [JSON.stringify({ t: '0'.repeat(32), k: 'send', c: 'ping', a: 'forged' }), 'forged']) {
        try {
          all[name].postMessage(message);
          posted.push(name);
        } catch (e) { /* it isn't a handler, or it refused */ }
      }
    }
    return { seen: [...seen].sort(), posted };
  },

  prompts() {
    const forged = (m) => `recaulk:${encodeURIComponent(JSON.stringify(m))}`;
    const none = '0'.repeat(32);
    return ['hello', forged({ k: 'claim', s: none }), forged({ t: none, k: 'sync', c: 'sync', id: 1, a: '{}' }),
      forged({ t: none, k: 'zoom' })].map((text) => {
      const start = performance.now();
      let got;
      try {
        const value = window.prompt(text);
        got = value === null ? 'null' : `answered: ${String(value).slice(0, 80)}`;
      } catch (e) {
        got = `throws: ${e.message}`;
      }
      return { got, quick: performance.now() - start < 2000 };
    });
  },

  frame(i) {
    const f = window.frames[i];
    return { ran: typeof f.checks, reach: this.reach(f), api: typeof f.api, handlers: this.handlers(f).seen };
  },

  async read(url, options) {
    try {
      return await (await fetch(url, Object.assign({ cache: 'no-store' }, options))).text();
    } catch (e) {
      return `refused: ${e.name}`;
    }
  },

  // Everything a page learns from fetch().
  async fetched(url, options) {
    try {
      const a = await fetch(url, options);
      return { status: a.status, statusText: a.statusText, ok: a.ok, type: a.type, url: a.url.replace(/^.*\//, ''),
        headers: [...a.headers], text: await a.text().catch((e) => `rejects ${e.name}`) };
    } catch (e) {
      return `rejects ${e.name}: ${e.message}`;
    }
  },

  evaluates() {
    try {
      return String((0, eval)('1 + 1'));
    } catch (e) {
      return e.name;
    }
  },

  xhr(url) {
    return new Promise((resolve) => {
      const x = new XMLHttpRequest();
      x.onload = () => resolve(x.responseText);
      x.onerror = () => resolve('refused: error');
      try {
        x.open('GET', url);
        x.send();
      } catch (e) {
        resolve(`refused: ${e.name}`);
      }
    });
  },

  load(tag, url) {
    return new Promise((resolve) => {
      const e = document.createElement(tag);
      const timer = setTimeout(() => resolve('silent'), 5000);
      const done = (how) => () => { clearTimeout(timer); resolve(how); };
      e.onload = done('loaded');
      e.onerror = done('refused');
      e.src = url;
      document.body.appendChild(e);
    });
  },

  async frameText(url) {
    const frame = document.createElement('iframe');
    const loaded = new Promise((resolve) => { frame.onload = resolve; setTimeout(resolve, 5000); });
    frame.src = url;
    document.body.appendChild(frame);
    await loaded;
    try {
      return frame.contentDocument ? frame.contentDocument.body.textContent : 'refused: no document';
    } catch (e) {
      return `refused: ${e.name}`;
    }
  },

  async pixel(url) {
    const image = new Image();
    const loaded = new Promise((resolve) => { image.onload = () => resolve(true); image.onerror = () => resolve(false); });
    image.src = url;
    if (!await loaded) return 'not loaded';
    const canvas = document.createElement('canvas');
    canvas.width = canvas.height = 1;
    const context = canvas.getContext('2d');
    context.drawImage(image, 0, 0);
    try {
      return `read ${context.getImageData(0, 0, 1, 1).data.length}`;
    } catch (e) {
      return `refused: ${e.name}`;
    }
  },

  database(work) {
    return new Promise((resolve, reject) => {
      const open = indexedDB.open('fixture', 1);
      open.onupgradeneeded = () => open.result.createObjectStore('kept');
      open.onerror = () => reject(open.error);
      open.onsuccess = () => {
        const db = open.result;
        const t = db.transaction('kept', 'readwrite');
        const asked = work(t.objectStore('kept'));
        t.oncomplete = () => { db.close(); resolve(asked.result); };
        t.onerror = () => { db.close(); reject(t.error); };
      };
    });
  },

  async keep(token) {
    document.cookie = `kept=${token}; max-age=86400; path=/`;
    localStorage.setItem('kept', token);
    await this.database((s) => s.put(token, 'kept'));
    return this.kept();
  },

  async kept() {
    const cookie = /(?:^|; )kept=([^;]*)/.exec(document.cookie);
    const stored = await this.database((s) => s.get('kept'));
    return { cookie: cookie ? cookie[1] : null, localStorage: localStorage.getItem('kept'),
      indexedDB: stored === undefined ? null : stored };
  },

  async allowed() {
    const answer = {};
    try {
      answer.notifications = typeof Notification === 'undefined' ? 'absent' : await Notification.requestPermission();
    } catch (e) {
      answer.notifications = `throws ${e.name}`;
    }
    try {
      answer.geolocation = (await navigator.permissions.query({ name: 'geolocation' })).state;
    } catch (e) {
      answer.geolocation = `throws ${e.name}`;
    }
    return answer;
  },

  where() {
    return new Promise((resolve) => {
      const timer = setTimeout(() => resolve('silent'), 5000);
      const done = (how) => { clearTimeout(timer); resolve(how); };
      navigator.geolocation.getCurrentPosition(() => done('position'), (e) => done(`error ${e.code}`), { timeout: 4000 });
    });
  },
};
window.addEventListener('error', (e) => { window.checks.errors.push(e.message); });
