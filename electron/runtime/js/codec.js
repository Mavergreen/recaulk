'use strict';
// The main process's IPC values are encoded and decoded here; the page's half is "codec" in renderer.js. Three
// places still do their own: the wrapper executeJavaScript runs in the page (electron/browser-window.js) stringifies
// its result there, BroadcastChannel's localStorage copy (renderer.js) is stringified and parsed in the page, and
// utilityProcess.postMessage (electron/utility-process.js) hands its message to the child process as it is.
//
// WebKit1's pages can't be told apart, and hold to electron/upstream's JSON: a value crosses as the channel's JSON.stringify
// leaves it, and arrives as JSON.parse made it. With an engine that names the document that speaks (attributed), a list of
// arguments, or a value, is one text of clone.js's, both ways. There clone.encode is used and never forRelease: clone.js says why.
const clone = require('./clone');

// The arguments of a message to a page, and of one from a page.
// The two directions are not paired with the page's codec: __electronSettleEval and the audio state message skip
// the page's encodeArgs, yet decodeArgs is applied to them here.
function encodeArgs(args, attributed) { return attributed ? clone.encode(args) : args; }
function decodeArgs(wireArgs, attributed) { return attributed ? clone.decode(wireArgs) : wireArgs; }

// What a handler gives back: a sendSync's returnValue, or an invoke's result.
// Without attribution an invoke's result goes on through send, so encodeArgs is applied to it too (electron/index.js), while
// the page applies only decodeResult to it.
function encodeResult(value, attributed) { return attributed ? clone.encode(value) : value; }

// The value of a script, from an engine that awaits it and writes it as text itself.
function decodeResult(text) { return clone.decode(text); }

// The string executeJavaScript's wrapper made in the page: {v}, {e} or {pending}. Anything else is the value.
function decodeEvalResult(raw) {
  try { return JSON.parse(raw || '{}'); } catch (err) { return { v: raw }; }
}

// A MessagePortMain message, which stays in this process: the receiver gets the sender's own object.
// stage 2: structured clone (QUEUE "IPC values must follow structured clone")
function clonePortMessage(message) { return message; }

module.exports = { encodeArgs, decodeArgs, encodeResult, decodeResult, decodeEvalResult, clonePortMessage };
