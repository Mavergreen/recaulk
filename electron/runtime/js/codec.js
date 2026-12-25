'use strict';
// Every IPC value the main process sends or receives is encoded or decoded here, and nowhere else. The page's half
// is "codec" in renderer.js.
//
// Nothing is converted yet: a value crosses as the channel's JSON.stringify leaves it, and arrives as JSON.parse
// made it.

// The arguments of a message to a page, and of one from a page.
// stage 2: structured clone (QUEUE "IPC values must follow structured clone")
function encodeArgs(args) { return args; }
function decodeArgs(wireArgs) { return wireArgs; }

// What a handler gives back: a sendSync's returnValue, or an invoke's result.
// stage 2: structured clone (QUEUE "IPC values must follow structured clone")
function encodeResult(value) { return value; }

// The string executeJavaScript's wrapper made in the page: {v}, {e} or {pending}. Anything else is the value.
function decodeEvalResult(raw) {
  try { return JSON.parse(raw || '{}'); } catch (err) { return { v: raw }; }
}

// A MessagePortMain message, which stays in this process: the receiver gets the sender's own object.
// stage 2: structured clone (QUEUE "IPC values must follow structured clone")
function clonePortMessage(message) { return message; }

module.exports = { encodeArgs, decodeArgs, encodeResult, decodeEvalResult, clonePortMessage };
