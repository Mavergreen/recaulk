// spec: ../host.m -- the preload half of the pane, in the embedder's isolated world: it says where the element is, whether
//       anything overlaps it, and whether a point is the guest's now. A sketch of the design's rules
//       (electron-webview-design-draft.md, "How (a) works", items 4 to 6), enough to measure them.
'use strict';
(function (scope) {
  var UNCERTAIN = {IFRAME: 1, CANVAS: 1, VIDEO: 1, OBJECT: 1, EMBED: 1};
  var REPLACED = {IMG: 1, svg: 1, INPUT: 1, TEXTAREA: 1, SELECT: 1, BUTTON: 1, HR: 1, PROGRESS: 1, METER: 1};

  function transparent(color) { return color === 'transparent' || /^rgba\(.*,\s*0\)$/.test(color); }
  function paints(element, style) {
    if (UNCERTAIN[element.nodeName] || REPLACED[element.nodeName]) return true;
    if (!transparent(style.backgroundColor) || style.backgroundImage !== 'none' || style.boxShadow !== 'none') return true;
    if (style.outlineStyle !== 'none' && parseFloat(style.outlineWidth) > 0) return true;
    if (['Top', 'Right', 'Bottom', 'Left'].some(function (side) {
      return style['border' + side + 'Style'] !== 'none' && parseFloat(style['border' + side + 'Width']) > 0;
    })) return true;
    for (var child = element.firstChild; child; child = child.nextSibling)
      if (child.nodeType === 3 && /\S/.test(child.data)) return true;
    return false;
  }
  function meets(a, b) {
    return a.width > 0 && a.height > 0 && a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom;
  }
  function raised(style) { return style.position !== 'static' && parseInt(style.zIndex, 10) > 0; }

  // The first element that overlaps PANE, or null: later in document order, or raised by a positive z-index (which may
  // name an element that is not in fact above, never miss one drawn by these rules); it paints or takes pointer events.
  function overlapping(pane, styleOf) {
    var box = pane.getBoundingClientRect();
    function visit(element, lifted) {
      if (element === pane) return null;
      var style = styleOf(element);
      if (style.display === 'none') return null;
      var holds = element.contains(pane), up = lifted || (!holds && raised(style));
      if (!holds && (up || pane.compareDocumentPosition(element) & 4) && meets(element.getBoundingClientRect(), box)
          && ((style.visibility === 'visible' && paints(element, style) && style.opacity !== '0')
              || (style.visibility === 'visible' && style.pointerEvents !== 'none')))
        return element;
      for (var child = element.firstElementChild; child; child = child.nextElementSibling) {
        var found = visit(child, up);
        if (found) return found;
      }
      return null;
    }
    return visit(pane.ownerDocument.body, false);
  }
  if (typeof module !== 'undefined') { module.exports = {overlapping: overlapping}; return; }

  var post = function (message) { scope.webkit.messageHandlers.pane.postMessage(message); };
  var styleOf = function (element) { return scope.getComputedStyle(element); };
  var sequence = 0, dirty = true, over = null, checks = 0, slowest = 0, shift = false;
  var pane = function () { return document.querySelector('webview'); };

  function moving(element) {
    return document.getAnimations().some(function (animation) {
      var target = animation.effect && animation.effect.target;
      return animation.playState === 'running' && target && target.contains(element);
    });
  }
  function clipOf(element) {
    var clip = {left: 0, top: 0, right: scope.innerWidth, bottom: scope.innerHeight};
    for (var up = element; up && up !== document.documentElement; up = up.parentElement) {
      if (up !== element && styleOf(up).overflowX === 'visible' && styleOf(up).overflowY === 'visible') continue;
      var r = up.getBoundingClientRect();
      clip = {left: Math.max(clip.left, r.left), top: Math.max(clip.top, r.top),
              right: Math.min(clip.right, r.right), bottom: Math.min(clip.bottom, r.bottom)};
    }
    return clip;
  }
  function look(fresh) {
    var element = pane();
    if (!element) return null;
    var running = moving(element);
    if (fresh || dirty || running || document.getAnimations().length) {
      var began = performance.now();
      over = overlapping(element, styleOf);
      slowest = Math.max(slowest, performance.now() - began);
      checks++;
      dirty = false;
    }
    var r = element.getBoundingClientRect(), c = clipOf(element);
    return {k: 'place', seq: ++sequence, t: performance.now(), x: r.left, y: r.top, w: r.width, h: r.height,
            cx: c.left, cy: c.top, cw: Math.max(0, c.right - c.left), ch: Math.max(0, c.bottom - c.top),
            over: over ? over.id || over.className || over.nodeName : '', moving: running};
  }
  function report() { var seen = look(false); if (seen) post(seen); }

  // Last among the frame's callbacks, so that what the page's own callbacks moved is seen in the same frame: the next
  // callback is asked for from a later task, after the page has asked for its own.
  var later = new MessageChannel();
  later.port1.onmessage = function () { scope.requestAnimationFrame(tick); };
  function tick() { report(); later.port2.postMessage(0); }

  scope.paneAt = function (x, y) {
    var seen = look(true), element = pane();
    if (!seen) return null;
    seen.mine = !seen.over && !seen.moving && document.elementFromPoint(x, y) === element;
    return seen;
  };
  scope.paneCost = function () {
    var began = performance.now();
    for (var i = 0; i < 20; i++) look(true);
    return {ms: (performance.now() - began) / 20, checks: checks, slowest: slowest};
  };
  // The guest gave the focus up at one end: it goes to the element's neighbour in the tab order.
  scope.paneLeave = function (back) {
    var order = Array.prototype.filter.call(document.querySelectorAll('input, button, webview, [tabindex]'), function (e) {
      return e.tabIndex >= 0;
    }).sort(function (a, b) { return a.tabIndex - b.tabIndex; });
    var next = order[(order.indexOf(pane()) + (back ? order.length - 1 : 1)) % order.length];
    next.focus();
    return next.id;
  };

  // What lands on the element itself was meant for the guest: the page never sees it.
  ['mousedown', 'mouseup', 'click', 'dblclick', 'contextmenu'].forEach(function (type) {
    scope.addEventListener(type, function (event) {
      if (event.target !== pane()) return;
      event.stopImmediatePropagation();
      event.preventDefault();
      post({k: 'swallowed', type: type, x: event.clientX, y: event.clientY, t: performance.now()});
    }, true);
  });
  scope.addEventListener('keydown', function (event) {
    if (event.key !== 'Tab') return;
    shift = event.shiftKey;
    setTimeout(function () { post({k: 'tabbed'}); }, 0);
  }, true);
  scope.addEventListener('focusin', function (event) {
    if (event.target === pane()) post({k: 'focus', back: shift});
  }, true);
  scope.addEventListener('scroll', function () { dirty = true; }, {capture: true, passive: true});
  scope.addEventListener('resize', function () { dirty = true; });
  new MutationObserver(function (records) {
    // the meter is the probe's instrument, and changes in every frame
    if (records.every(function (r) { return r.target.closest && r.target.closest('#meter') && r.target.id !== 'sentinel'; })) return;
    dirty = true;
    report();
  }).observe(document, {subtree: true, childList: true, attributes: true, characterData: true});
  scope.requestAnimationFrame(tick);
})(typeof window === 'undefined' ? null : window);
