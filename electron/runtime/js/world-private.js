// Our own world, which neither the page nor the app can see: a heartbeat, that the page has been parsed, and whether it can be heard. Run as
// world-common.js says, with {secret, webviewTag}. It has no Electron API and takes nothing from the host.
function ({ secret, webviewTag }) {
  const MARK = '__recaulk';
  if (MARK in window) { window[MARK].again(); return; }
  const { getter, hostChannel, listen } = worlds;
  const read = {};
  for (const name of ['paused', 'ended', 'muted', 'volume']) read[name] = getter(HTMLMediaElement.prototype, name);
  const playing = new Set();
  let told = false;
  let parsed = false;

  const audible = (element) => !read.paused(element) && !read.ended(element) && !read.muted(element) && read.volume(element) > 0;
  function tell() {
    // One that was taken out of the page while it played sends no event that passes the document.
    for (const element of playing) if (!audible(element)) playing.delete(element);
    const now = playing.size > 0;
    if (!host.connected() || told === now) return;
    told = now;
    host.post('audio', undefined, undefined, clone.encode({ audible: told }));
  }
  function onMedia({ target }) {
    try { if (audible(target)) playing.add(target); } catch { return; }      // not a media element
    tell();
  }
  const tellParsed = () => { if (parsed && host.connected()) host.post('parsed'); };
  // The page can send an event of its own making
  function onParsed(event) {
    if (!event.isTrusted || parsed) return;
    parsed = true;
    tellParsed();
  }
  function hear() {
    listen(window, 'DOMContentLoaded', onParsed, true);
    for (const name of ['play', 'playing', 'pause', 'ended', 'emptied', 'volumechange']) listen(document, name, onMedia, true);
  }

  const host = hostChannel(secret, () => { told = false; tellParsed(); tell(); });
  Object.defineProperty(window, MARK, { value: Object.freeze({ again() { host.again(); hear(); } }) });
  hear();
  // Stage 2 has no guest. Report the attempt without reading any attributes
  // or creating a view. A page can respond to the error by changing the DOM.
  if (webviewTag === true) {
    const nodeType = getter(Node.prototype, 'nodeType');
    const localName = getter(Element.prototype, 'localName');
    let reported = false;
    function refuse(element, seen) {
      if (element.namespaceURI !== 'http://www.w3.org/1999/xhtml' || seen.has(element)) return;
      seen.add(element);
      if (!reported && host.connected()) {
        reported = true;
        host.post('webview-unavailable');
      }
      console.error('<webview> cannot attach because this runtime has no guest view');
      setTimeout(() => worlds.dispatch(element, new Event('error')), 0);
    }
    function scan(node, seen) {
      if (!node || nodeType(node) !== 1) return;
      if (localName(node) === 'webview') refuse(node, seen);
      for (const element of Element.prototype.querySelectorAll.call(node, 'webview')) refuse(element, seen);
    }
    new MutationObserver((records) => {
      // An inserted subtree and its children can appear in the same batch.
      const seen = new Set();
      for (const record of records) for (const added of record.addedNodes) scan(added, seen);
    }).observe(document, { childList: true, subtree: true });
    scan(getter(Document.prototype, 'documentElement')(document), new Set());
  }
  // The main process calls a page that stops sending this unresponsive.
  setInterval(() => { if (host.connected()) host.post('beat'); tell(); }, 2000);
}
