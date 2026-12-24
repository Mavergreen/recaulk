// spec: probe.m "context-bridge" early_tamper_refused -- the page's first script, in index.html and late.html:
//       an attacker who has read bridge.js and runs before anything else on the page. It wraps what the page
//       half of the bridge would use to take the channel node in its handshake (addEventListener, Reflect.apply,
//       MouseEvent's relatedTarget getter), keeps any node it sees, and can then forge a sentinel call with it.
//       Against an install at document start it must see nothing; against a late one it does (the control).
(function () {
  var captured = null;
  var addOriginal = EventTarget.prototype.addEventListener, applyOriginal = Reflect.apply;
  var related = Object.getOwnPropertyDescriptor(MouseEvent.prototype, 'relatedTarget');
  function keep(node) {
    if (!captured && node && node.nodeType === 1) captured = node;
  }
  EventTarget.prototype.addEventListener = function (type) {
    if (typeof type === 'string' && type.indexOf('recaulk-') === 0)
      applyOriginal(addOriginal, this, [type, function (e) { keep(applyOriginal(related.get, e, [])); }, true]);
    return applyOriginal(addOriginal, this, arguments);
  };
  Reflect.apply = function (f, self, args) {
    var result = applyOriginal(f, self, args);
    if (f === related.get) keep(result);
    // the channel's attributes, read or written on the node
    if (args && typeof args[0] === 'string' && /^[qrk](-|$)/.test(args[0])) keep(self);
    return result;
  };
  Object.defineProperty(MouseEvent.prototype, 'relatedTarget', {configurable: true, enumerable: true,
    get: function () { var node = applyOriginal(related.get, this, []); keep(node); return node; }});
  window.probeAttack = {
    captured: function () { return captured !== null; },
    forge: function () {
      if (!captured) return;
      captured.setAttribute('q-preload', '{"op":"call","key":"api","name":"sentinel","args":["early"]}');
      captured.dispatchEvent(new Event('to-preload'));
    }
  };
})();
