// main.js puts describe() before this.
const { contextBridge, ipcRenderer } = require('electron');
const element = () => {
  const e = document.createElement('div');
  e.innerHTML = '<i>a</i><i>b</i>';
  e.setAttribute('data-kept', 'word');
  return e;
};
const files = () => {
  const all = new DataTransfer();
  all.items.add(new File(['ab'], 'n.txt', { lastModified: 5 }));
  return all.files;
};
const caught = (f) => {
  try { f(); } catch (e) { return e; }
  throw new Error('nothing was thrown');
};
const filled = (store) => { store.setItem('kept', 'word'); return store; };
const more = (value) => { value.added = 'later'; return value; };
const MAKE = {
  'an ordinary object': () => ({ a: 1 }),
  'a NodeList': () => element().querySelectorAll('i'),
  'a live NodeList': () => element().childNodes,
  'a NodeList with a property added': () => more(element().querySelectorAll('i')),
  'an HTMLCollection': () => element().children,
  'an element\'s attributes': () => element().attributes,
  'the elements of a form with named fields': () => {
    const form = document.createElement('form');
    form.innerHTML = '<input name="first" value="a"><input name="second" value="b">';
    return form.elements;
  },
  'an element with a property that the preload added': () => more(element()),
  'an element with a property that the page added': () => document.getElementById('of-the-page'),
  'an empty FileList': () => { const e = document.createElement('input'); e.type = 'file'; return e.files; },
  'a FileList with a file': files,
  'sessionStorage with an entry': () => filled(sessionStorage),
  'localStorage with an entry': () => filled(localStorage),
  'a dataset': () => element().dataset,
  'an Event': () => new Event('made', { bubbles: true }),
  'an Event with a property added': () => more(new Event('made')),
  'a CustomEvent': () => new CustomEvent('made', { detail: { a: 1 } }),
  'an Event that was dispatched': () => {
    const e = element();
    let got = null;
    e.addEventListener('click', (event) => { got = event; });
    e.click();
    return got;
  },
  'a DOMException that was made': () => new DOMException('m', 'AbortError'),
  'a DOMException from querySelector': () => caught(() => document.querySelector('[')),
  'a DOMException from atob': () => caught(() => atob('%')),
  'a DOMException from a fetch': async () => {
    const stop = new AbortController();
    stop.abort();
    return fetch(location.href, { signal: stop.signal }).then(() => { throw new Error('nothing was thrown'); }, (e) => e);
  },
  'a NodeList inside an object': () => ({ list: element().querySelectorAll('i') }),
};
const failed = (e) => `${e && e.name}: ${e && e.message}`;
// As text, so that the bridge changes nothing of it.
const api = {
  names: () => Object.keys(MAKE),
  async send(name) {
    let value;
    try { value = await MAKE[name](); } catch (e) { return JSON.stringify({ 'could not be made': failed(e) }); }
    const it = describe(value);
    try {
      return JSON.stringify({ it, 'comes back': describe(await ipcRenderer.invoke('object', value)) });
    } catch (e) {
      return JSON.stringify({ it, rejects: failed(e) });
    }
  },
  async get(name) {
    try { return JSON.stringify({ arrives: describe(await ipcRenderer.invoke('object of the app', name)) }); } catch (e) { return JSON.stringify({ rejects: failed(e) }); }
  },
};
if (process.contextIsolated) contextBridge.exposeInMainWorld('objects', api);
else window.objects = api;
