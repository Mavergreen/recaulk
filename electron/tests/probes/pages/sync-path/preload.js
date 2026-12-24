// spec: probe.m "sync-path" -- the preload world's half, run as the body of function (recaulkRole) at document
//       start in the world "preload": role "main" in the main frame only, role "frame" in every frame, where it
//       acts only in a subframe. Its hello to the reply handler "sync" brings this document's tokens, one per
//       candidate (null for a candidate the host lacks); in a new main document also the last one's, as "stale".
//       It reports what it saw in the messages "done" (first document) and "done2" (the next).
'use strict';
var handler = window.webkit.messageHandlers.sync;
var CANDIDATES = ['scheme', 'prompt'];
var SIZES = [1024, 65536, 1048576, 8388608];

function post(message) { return handler.postMessage(message); }

function hex(bytes) {
  var a = new Uint8Array(bytes), s = '';
  crypto.getRandomValues(a);
  for (var i = 0; i < a.length; i++) s += (a[i] < 16 ? '0' : '') + a[i].toString(16);
  return s;
}

// One synchronous call; the answer object, or {refused: how} when the host did not answer it.
var send = {
  scheme: function (token, payload) {
    var xhr = new XMLHttpRequest();
    try {
      xhr.open('POST', 'recaulk-sync://call/' + token, false);
      xhr.send(payload);
    } catch (e) {
      return {how: 'threw ' + e.name + ': ' + e.message};
    }
    return xhr.status === 200 ? {text: xhr.responseText} : {how: 'status ' + xhr.status};
  },
  prompt: function (token, payload) {
    var text = prompt('recaulk-sync:' + token, payload);
    return text === null ? {how: 'null'} : {text: text};
  }
};
function call(candidate, token, op, tag, data, key) {
  var sent = send[candidate](token, JSON.stringify({op: op, tag: tag, data: data, key: key || null}));
  if (sent.text === undefined) return {refused: sent.how};
  try {
    return JSON.parse(sent.text);
  } catch (e) {
    return {refused: 'unparsed'};
  }
}

function measure(candidate, token) {
  var facts = {};
  // _blocks: a timer due at once must not run while the call blocks
  var fired = false, data = hex(8);
  setTimeout(function () { fired = true; }, 0);
  var answer = call(candidate, token, 'blocks', 'blocks', data);
  facts.blocks = {answer: answer.ok === true && answer.echo === data, timer_fired_during: fired};
  if (!facts.blocks.answer) facts.blocks_how = answer.refused || 'wrong answer';
  // _host_answers_while_busy
  var started = Date.now();
  answer = call(candidate, token, 'busy', 'busy', 'busy');
  facts.busy = {answered: answer.ok === true && answer.echo === 'busy', page_waited_ms: Date.now() - started};
  // _reentrant: the answer needs what this bridge message brings, posted just before the call
  var key = candidate + '-' + hex(4), value = hex(8);
  var asked = post({kind: 'async', key: key, value: value});
  answer = call(candidate, token, 'reentrant', 'reentrant', '', key);
  facts.reentrant = {completed: answer.ok === true, used_async_value: answer.value === value};
  facts.replied = asked.then(function (reply) { return reply === 'async-ok'; }, function () { return false; });
  // _payload_limit: the largest size that round-trips, trying each in turn until one does not
  facts.payload = {largest: 0};
  for (var i = 0; i < SIZES.length; i++) {
    var payload = new Array(SIZES[i] + 1).join('x');
    answer = call(candidate, token, 'echo', 'payload', payload);
    if (answer.ok !== true || answer.echo !== payload) {
      facts.payload.failed = SIZES[i] + ': ' + (answer.refused || 'not echoed');
      break;
    }
    facts.payload.largest = SIZES[i];
  }
  return facts;
}

function whenLoaded(then) {
  if (document.readyState === 'complete') then();
  else window.addEventListener('load', function () { then(); });
}

// The first document: after the page's own scripts (its attacker among them) have run, measure each candidate,
// then embed a same-origin frame, whose own preload calls with its own tokens.
function first(tokens) {
  var facts = {};
  CANDIDATES.forEach(function (candidate) {
    if (tokens[candidate]) facts[candidate] = measure(candidate, tokens[candidate]);
  });
  var replies = CANDIDATES.filter(function (c) { return facts[c]; }).map(function (candidate) {
    return facts[candidate].replied.then(function (replied) {
      facts[candidate].reentrant.async_replied = replied;
      delete facts[candidate].replied;
    });
  });
  Promise.all(replies).then(function () {
    var frame = document.createElement('iframe');
    frame.src = '/sync-path/frame.html';
    document.body.appendChild(frame);
    post({kind: 'done', facts: facts});
  });
}

// The next document: the last document's tokens must be refused, this one's accepted.
function second(tokens) {
  var facts = {};
  CANDIDATES.forEach(function (candidate) {
    if (!tokens[candidate] || !tokens.stale[candidate]) return;
    var stale = call(candidate, tokens.stale[candidate], 'echo', 'stale', 'stale');
    var fresh = call(candidate, tokens[candidate], 'echo', 'stale-control', 'fresh');
    facts[candidate] = {stale_answered: stale.ok === true, control_answered: fresh.ok === true && fresh.echo === 'fresh'};
  });
  post({kind: 'done2', facts: facts});
}

if (recaulkRole === 'main') {
  post({kind: 'hello'}).then(function (tokens) {
    if (tokens.stale) second(tokens);
    else whenLoaded(function () { first(tokens); });
  });
} else if (window !== window.top) {
  post({kind: 'hello'}).then(function (tokens) {
    CANDIDATES.forEach(function (candidate) {
      if (tokens[candidate]) call(candidate, tokens[candidate], 'echo', 'frame', 'frame');
    });
    post({kind: 'frame-done'});
  });
}
