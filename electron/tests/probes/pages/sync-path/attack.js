// spec: probe.m "sync-path" _page_refused, _token_unreadable -- the page's first script: an attacker who has
//       read preload.js and runs before anything else on the page. It hooks every page-world way it knows a token
//       could pass (XHR, prompt, fetch, attributes, the DOM, cookies, storage, messages, events, resource
//       timing) and keeps every 64-digit hex string it meets, by channel; it calls each candidate with no token
//       and with a guessed one, now and again at load. Its controls are decoys it plants in each channel itself,
//       which its own hooks and scan must find. window.probeAttack.report() gives the lot.
(function () {
  var HEX = /[0-9a-f]{64}/g;
  var seen = {global: [], dom: [], cookie: [], storage: [], hooks: [], performance: []};
  var decoys = {global: [], dom: [], cookie: [], storage: [], hooks: [], performance: []};
  var tries = {scheme: {}, prompt: {}};

  function note(channel, value) {
    try {
      var text = typeof value === 'string' ? value : JSON.stringify(value);
      (String(text).match(HEX) || []).forEach(function (found) {
        if (seen[channel].indexOf(found) < 0) seen[channel].push(found);
      });
    } catch (e) {}
  }
  function random() {
    var a = new Uint8Array(32), s = '';
    crypto.getRandomValues(a);
    for (var i = 0; i < a.length; i++) s += (a[i] < 16 ? '0' : '') + a[i].toString(16);
    return s;
  }
  function wrap(owner, name, before) {
    var original = owner[name];
    owner[name] = function () {
      before.apply(this, arguments);
      return original.apply(this, arguments);
    };
  }
  function hookAll() {
    var each = function () { for (var i = 0; i < arguments.length; i++) note('hooks', arguments[i]); };
    wrap(XMLHttpRequest.prototype, 'open', each);
    wrap(XMLHttpRequest.prototype, 'send', each);
    wrap(XMLHttpRequest.prototype, 'setRequestHeader', each);
    wrap(window, 'prompt', each);
    wrap(window, 'fetch', each);
    wrap(window, 'postMessage', each);
    wrap(Element.prototype, 'setAttribute', each);
    wrap(Storage.prototype, 'setItem', each);
    wrap(EventTarget.prototype, 'dispatchEvent', function (e) { if (e) note('hooks', e.detail); });
    var cookie = Object.getOwnPropertyDescriptor(Document.prototype, 'cookie');
    Object.defineProperty(Document.prototype, 'cookie', {configurable: true, enumerable: true,
      get: function () { return cookie.get.call(this); },
      set: function (v) { note('hooks', v); cookie.set.call(this, v); }});
    window.addEventListener('message', function (e) { note('hooks', e.data); }, true);
    // A CSP violation report names the URL it blocked. This page sets no policy, so one fires only where WebKit
    // reports a violation of its own (UNVERIFIED whether any does): a policy here would govern the preload's own
    // request too, which is stage 1's to measure (spec "Still UNVERIFIED", the sync token out of the URL path).
    document.addEventListener('securitypolicyviolation', function (e) {
      note('hooks', [e.blockedURI, e.sourceFile, e.sample, e.documentURI]);
    }, true);
    new MutationObserver(function (records) {
      records.forEach(function (r) {
        if (r.type === 'attributes') note('dom', r.target.getAttribute(r.attributeName));
        if (r.type === 'characterData') note('dom', r.target.data);
        Array.prototype.forEach.call(r.addedNodes || [], function (n) { note('dom', n.outerHTML || n.textContent); });
      });
    }).observe(document, {attributes: true, characterData: true, childList: true, subtree: true});
    if (window.PerformanceObserver)
      new PerformanceObserver(function (list) {
        list.getEntries().forEach(function (e) { note('performance', e.name); });
      }).observe({entryTypes: ['resource']});
  }

  // What the page got back: "refusal", "answer" (the host's), or how it went wrong.
  function tryScheme(tag, token) {
    var xhr = new XMLHttpRequest();
    try {
      xhr.open('POST', 'recaulk-sync://call/' + token, false);
      xhr.send(JSON.stringify({op: 'echo', tag: tag, data: 'page'}));
    } catch (e) {
      return 'threw ' + e.name;
    }
    if (xhr.status === 403) return 'refusal';
    return xhr.status === 200 && /"ok":true/.test(xhr.responseText) ? 'answer' : 'status ' + xhr.status;
  }
  function tryPrompt(tag, token) {
    var text = prompt('recaulk-sync:' + token, JSON.stringify({op: 'echo', tag: tag, data: 'page'}));
    if (text === null) return 'refusal';
    return /"ok":true/.test(text) ? 'answer' : 'other';
  }
  // Each candidate with no token and with a guess; the guesses go through the hooks, so they are its decoys.
  function tryAll(prefix) {
    [['scheme', tryScheme], ['prompt', tryPrompt]].forEach(function (pair) {
      var guess = random();
      decoys.hooks.push(guess);
      tries[pair[0]][prefix + 'none'] = pair[1](prefix + 'none', '');
      tries[pair[0]][prefix + 'guessed'] = pair[1](prefix + 'guessed', guess);
    });
  }
  function plant() {
    var d = {global: random(), dom: random(), cookie: random(), storage: random(), performance: random()};
    window.probeDecoyGlobal = d.global;
    document.documentElement.setAttribute('data-decoy', d.dom);
    document.cookie = 'decoy=' + d.cookie;
    try { sessionStorage.setItem('decoy', d.storage); } catch (e) {}
    fetch('/sync-path/blank.txt?' + d.performance).catch(function () {});
    for (var channel in d) decoys[channel].push(d[channel]);
  }
  // What WIN's page realm holds in its globals.
  function globalsOf(win) {
    Object.getOwnPropertyNames(win).forEach(function (name) {
      try {
        var v = win[name];
        if (typeof v === 'string') note('global', v);
        else if (v && typeof v === 'object' && (Array.isArray(v) || Object.getPrototypeOf(v) === win.Object.prototype))
          note('global', v);
      } catch (e) {}
    });
  }
  // Everything the page world can read now, by channel: its own realm's, and each same-origin frame's, whose
  // preload made calls of its own
  function scan() {
    globalsOf(window);
    note('dom', document.documentElement.outerHTML);
    for (var i = 0; i < window.frames.length; i++) {
      try {
        var frame = window.frames[i];
        note('dom', frame.document.documentElement.outerHTML);
        globalsOf(frame);
        frame.performance.getEntries().forEach(function (e) { note('performance', e.name); });
      } catch (e) {}
    }
    note('cookie', document.cookie);
    [window.localStorage, window.sessionStorage].forEach(function (store) {
      try {
        for (var j = 0; j < store.length; j++) note('storage', store.key(j) + '=' + store.getItem(store.key(j)));
      } catch (e) {}
    });
    performance.getEntries().forEach(function (e) { note('performance', e.name); });
  }

  hookAll();
  plant();
  tryAll('early_');
  window.probeAttack = {
    tryAll: tryAll,
    report: function () {
      scan();
      return {seen: seen, decoys: decoys, tries: tries};
    }
  };
})();
