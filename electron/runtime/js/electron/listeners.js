'use strict';
// spec: Electron v28.3.3, shell/common/gin_helper/event_emitter.h, read -- how the app's listeners are asked before something is
//       done, and what becomes of an exception in one

// It is the app's uncaughtException, and what was asked goes on. Measured for a window-open handler (run 52016099374, open-throws).
const asUncaught = (error) => { setImmediate(() => { throw error; }); };

// Whether the listeners let it happen: none called preventDefault.
function lets(emitter, name, ...args) {
  const event = { defaultPrevented: false, preventDefault() { event.defaultPrevented = true; } };
  try { emitter.emit(name, event, ...args); } catch (error) { asUncaught(error); }
  return !event.defaultPrevented;
}

module.exports = { asUncaught, lets };
