'use strict';
// The main process's IPC values are encoded and decoded here; the page's half is "codec" in renderer.js. Three
// places still do their own: the wrapper executeJavaScript runs in the page (electron/browser-window.js) stringifies
// its result there, BroadcastChannel's localStorage copy (renderer.js) is stringified and parsed in the page, and
// utilityProcess.postMessage (electron/utility-process.js) hands its message to the child process as it is.
//
// Nothing is converted yet: a value crosses as the channel's JSON.stringify leaves it, and arrives as JSON.parse
// made it.

// The arguments of a message to a page, and of one from a page.
// stage 2: structured clone (QUEUE "IPC values must follow structured clone")
// The two directions are not paired with the page's codec: __electronSettleEval and the audio state message skip
// the page's encodeArgs, yet decodeArgs is applied to them here.
function encodeArgs(args) { return args; }
function decodeArgs(wireArgs) { return wireArgs; }

// What a handler gives back: a sendSync's returnValue, or an invoke's result.
// stage 2: structured clone (QUEUE "IPC values must follow structured clone")
// An invoke's result goes on through send, so encodeArgs is applied to it too (electron/index.js), while the page
// applies only decodeResult to it.
function encodeResult(value) { return value; }

// The string executeJavaScript's wrapper made in the page: {v}, {e} or {pending}. Anything else is the value.
function decodeEvalResult(raw) {
  try { return JSON.parse(raw || '{}'); } catch (err) { return { v: raw }; }
}

// A MessagePortMain message, which stays in this process: the receiver gets the sender's own object.
// stage 2: structured clone (QUEUE "IPC values must follow structured clone")
function clonePortMessage(message) { return message; }

module.exports = { encodeArgs, decodeArgs, encodeResult, decodeEvalResult, clonePortMessage };
