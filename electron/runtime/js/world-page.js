// The page's world: contextBridge's half there, and nothing else. It is here only when the view has a preload. Run as
// world-common.js says, with {nonce}.
function ({ nonce }) {
  // The page may have replaced everything when this runs again, as after document.open(). So the mark is read with `in`, which
  // calls nothing, and no function meets the nonce. The mark is on the document, not on the global object that the page lists.
  const MARK = 'recaulk-page';
  if (MARK in document) return;
  const { bridgeHalf, createElement, dispatch, getter, listen, setAttribute, unlisten } = worlds;
  const { apply } = Reflect;
  const { defineProperty } = Object;
  const { eval: evaluate, Error: Error_, Event: Event_, String: String_, TypeError: TypeError_ } = window;
  const relatedTarget = getter(MouseEvent.prototype, 'relatedTarget');
  defineProperty(document, MARK, { __proto__: null, value: true });

  // The page's functions run inside an event of a throwaway element, so that window.event never shows them the node.
  // Measured on Aqua WebKit 9625.2.8.11.9.3: electron/tests/probes/pages/context-bridge/bridge.js, "platform".
  function shielded(run) {
    const throwaway = createElement(document, 'span');
    listen(throwaway, 'run', run);
    dispatch(throwaway, new Event_('run'));
  }

  function serve(m, half) {
    if (m.op === 'expose') {
      if (m.key in window) throw new Error_('Cannot bind an API on top of an existing property on the window object');
      defineProperty(window, m.key, { __proto__: null, value: half.decodeFrozen(m.v), enumerable: true });
      return undefined;
    }
    if (m.op === 'eval') return evaluate(m.src);
    if (m.op !== 'run') return half.refuse();
    try {
      const f = evaluate(`(${m.src})`);
      if (typeof f !== 'function') throw new TypeError_('Expected script to result in a function but a non-function type was found');
      return apply(f, null, half.decodeAll(m.args));
    } catch (e) {
      throw new Error_(String_(e));
    }
  }

  // The two worlds' scripts run in no fixed order, so whichever is second finishes this: the preload's half offers the node at
  // once, and again when it hears hello. The names are secret because the nonce is; after this neither opens anything.
  const GIVE = `recaulk-give-${nonce}`;
  const HELLO = `recaulk-hello-${nonce}`;
  const onGive = (event) => {
    const node = relatedTarget(event);
    if (node === null) return;
    unlisten(document, GIVE, onGive, true);
    bridgeHalf('page', 'preload', window, shielded, serve).attach(node);
    setAttribute(node, 'taken', '');
  };
  listen(document, GIVE, onGive, true);
  dispatch(document, new Event_(HELLO));
}
