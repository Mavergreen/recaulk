# Aqua WebKit needs and declared Electron deviations

This register tracks every behavior where Electron conversion wants an
upstream change in Aqua WebKit (`9625.2.8.11.9.3` / `9625.2.8.11.9.4`).
Each entry records the measured evidence, the current Recaulk
workaround or declared deviation, and the exact condition that retires
that workaround when Aqua WebKit changes.

Policy (2026-12-31): record the upstream need here, keep converting via
a declared deviation in the Electron layer, then work through proposed
Aqua WebKit changes one at a time and delete each workaround as its
upstream fix lands.

## Active needs (blocking or approved deviations)

### AWK-01 — `document.cookie` and `Set-Cookie` on custom URL schemes (P6)

- **Status:** Declared deviation approved — Option 2 (2026-12-31).
  Unblocks Task 17 for non-cookie custom-scheme privileges once each
  privilege's security boundary is verified.
- **Upstream change needed:** Allow registered custom URL schemes
  (configured via `setURLSchemeHandler:forURLScheme:` /
  `_registerURLSchemeAsSecure:` or an explicit opt-in) to read and
  write cookies through `document.cookie` and `Set-Cookie`.
- **Measured evidence:** Run B `52170335420` (`stage2-facts: FAIL P6`)
  and local 10.9.5 probes in `tests/electron/stage2.md` (`e07db56`).
  `Set-Cookie` headers, `defaultDataStore`, `NSHTTPCookieOriginURL`,
  `setCookiePolicy:Always`, `_setCookieAcceptPolicy:Always`,
  `_setCookieEnabled:YES`, and `_registerURLSchemeAsSecure:@"eapp"`
  (`isSecureContext=true`) all left `eapp://bundle.test` with
  `document.cookie=""`, `hdrJar=0`, and `jsJar=0`.
  `WKHTTPCookieStore -getCookiesForURL:` returned `1` for
  `eapp://bundle.test/a.html` after native insertion while the page
  still read `""`. `_setShouldRelaxThirdPartyCookieBlocking:` raised
  `NSObjectNotAvailableException` (Safari-only). Control
  `http://127.0.0.1` read `hdr=1; js=1; nat=1`.
- **Current workaround / deviation:** Serve registered custom schemes
  directly through `WKURLSchemeHandler` (`EHWKSchemes.m`), preserving
  `<scheme>://<host>` and relaunch persistence, and declare
  `document.cookie` / `Set-Cookie` as `partial` (`unavailable`).
  Apps requiring custom-scheme cookies remain flagged/refused until
  upstream lands.
- **Removal trigger:** A published Aqua WebKit build where
  `document.cookie` and `Set-Cookie` round-trip on `eapp://bundle.test`
  with the P6 probe passing alongside `http://127.0.0.1`.

### AWK-02 — `file:` page `fetch()` / `XMLHttpRequest` to sibling files (F10)

- **Status:** Declared deviation approved (2026-12-31).
- **Upstream change needed:** Support Electron's default
  `grantFileProtocolExtraPrivileges` behavior (fetching sibling local
  files from a `file:` document) when requested by the embedder.
- **Measured evidence:** Run C `52889579346` reported
  `CASE wk file_page_fetches_a_file NOTRUN partial: WebKit refuses what
  Electron allows by default` (`fetch` returned `TypeError: Load
  failed`, `XMLHttpRequest` returned `refused`).
- **Current workaround / deviation:** Kept visible as `partial` in
  `wk_bridge` and `tests/electron/stage2.md` (never reported as a
  pass).
- **Removal trigger:** Aqua WebKit supports embedder-controlled
  `file:` sibling fetch/XHR and `file_page_fetches_a_file` passes both
  the default-allowed and fuse-off-refused cases.

### AWK-03 — Public `WKWebView` teardown (`_close`) and direct `paste:`

- **Status:** Declared deviation approved (2026-12-31).
- **Upstream change needed:** Expose public API for deterministic
  `WKWebView` teardown (replacing three `_close` calls) and direct
  paste (replacing `paste:` on `WKWebView`).
- **Measured evidence:** Task 12 `drydock-objc` diagnostic (`2706965`)
  reports 4 `spi` findings: three `_close` calls (`EHWKWipe`,
  `EHWKStore`, `EHWKView`) and one `paste:` call (`EHWKPage`).
- **Current workaround / deviation:** Private selectors remain in
  place under the approved deviation.
- **Removal trigger:** Aqua WebKit declares public equivalents in its
  headers/overlay and `drydock-objc` reports 0 `spi` findings without
  the deviation.

## Existing runtime workarounds (`// platform: Aqua WebKit`)

These workarounds are already implemented in `electron/runtime/host/`.
Each stays until its Aqua WebKit behavior changes and the linked test
passes without it.

| ID | Area | Location | Current workaround | Removal trigger |
| --- | --- | --- | --- | --- |
| AWK-04 | `WKDownload` resume data format & silent start failure | `EHWKDownload.m:16, 196` | `EHWKResumeData()` writes both keyed-archive and plist keys; tracks unstarted failures | `WKWebView` resumes raw `WKDownload` data and always invokes its start block |
| AWK-05 | Custom scheme MIME type & validation | `EHWKSchemes.m:40, 131` | Validates RFC 3986 / duplicates before calling WebKit; `typeOfFile:` supplies MIME types | WebKit returns errors instead of throwing and sniffs MIME types when omitted |
| AWK-06 | `WKHTTPCookieStore` consistency & events | `EHWKStore.m:137, 150, 272` | Filters expired cookies, handles delayed removal reads, diffs cookies on coarse change events | Store reflects removals immediately, omits expired entries, and emits per-change events |
| AWK-07 | Mixed-content default under SDK `< 10.11` | `EHWKPreferences.h:10`, `INGREDIENTS.md:71` | Launcher/converter writes `AquaWebKitSDKAlignedBehaviors.BlockOrUpgradeMixedContent = true` (and `electron-launcher` carries declared `sdk-pin` SDK 10.11 / min 10.9) | Default policy blocks/upgrades mixed content without requiring the plist opt-in or SDK 10.11 |
| AWK-08 | `WKWebView` navigation, `beforeunload`, `URL`, `interactionState`, `undo:` | `EHWKView.m:146, 269, 641, 698, 736, 749, 796, 814, 857, 917, 950, 984, 1076, 1110, 1168, 1316, 1328, 1354, 1412, 1470, 1504, 1773, 1824, 1891` | Explicit state tracking, timeout/error mapping, synthetic load-end delivery, and undo handling | Remove individual workarounds as upstream fixes pass `wk_loads` / `wk_panels` / `engine-wk` |
| AWK-09 | Blank child document script injection | `EHWKEngine.m:113`, `wk_panels.m:267` | Tracks child creation so missing initial scripts cannot silently bypass preload rules | User scripts run in the initial blank child document (`window.open()`) |
| AWK-10 | `WebFrame::info` document URL timing | `EHWKBridge.m:309` | Resolves the speaking document's URL against tracked document state | `WKFrameInfo` reports the speaking document's committed URL reliably |
| AWK-11 | HTTP credential clearing per store (`session.clearAuthCache`, P1) | `EHWKStore.m:383-390`, `stage2.md:514, 525` | Logs partial warning and calls completion; clearing all website data leaves saved HTTP credentials behind | `WKWebsiteDataStore` removes per-store HTTP credentials and P1 credential-clearing check passes |
| AWK-12 | Cache size query (`session.getCacheSize`) | `EHWKStore.m:378-381` | Records `api:Session#getCacheSize` and returns `0` | Public API reports a store's disk/memory cache byte count |
| AWK-13 | Permission delegate without a visible window | `wk_panels.m:481`, Run C `4d06016` | Permission fixture shows two visible app windows in the disposable guest; unit test calls delegate directly | `WKWebView` invokes permission delegates for offscreen/hidden pages too (or documents the window requirement) |
| AWK-14 | Draggable page regions (`pointDragsWindow:` / `-webkit-app-region: drag`) | `EHWKView.m:1814` | Returns `NO` (queued for Stage 3) | Public API reports which page regions initiate window drags |
| AWK-15 | Public `beforeunload` delegate & user-gesture accounting | `EHWKView.m:269`, `wk_bridge.m:945` | Uses private `_webView:runBeforeUnloadConfirmPanelWithMessage:initiatedByFrame:completionHandler:`; injected scripts count as user gestures | Public `beforeunload` delegate exists and injected scripts do not count as user activation |
| AWK-16 | Public notifications permission delegate | Run B `52170335420`, Stage 2 plan Task 11 | Denied and reported `unavailable` (only private selector exists) | Public delegate handles notification permission requests |
| AWK-17 | Custom scheme upload body stream | `EHWKSchemes.m:95` | Refuses custom-scheme uploads with `NSURLErrorRequestBodyStreamExhausted` when `HTTPBody` is nil | `WKURLSchemeTask` exposes readable upload body / stream data |
| AWK-18 | Storage flush timing on view close | `probe.m:1262`, Run C `3114a75` | Probe/fixture notes async disk flush after view close; converted store cleanup retries `Errno 66` without repeating launches | Deterministic flush or completion guarantee on `WKWebsiteDataStore` / view teardown |
| AWK-19 | Granular custom-scheme privilege flags (`standard` / `secure` / `fetch` / `CORS`) | Task 17 10.9.5 probe (2026-12-31) | Aqua WebKit grants `isSecureContext=true`, `fetch`, `pushState`, `localStorage`, `indexedDB`, `crypto.subtle`, and CORS to any `setURLSchemeHandler:` scheme even without `_registerURLSchemeAsSecure:` | Embedder can withhold `secure`, `fetch`, and `CORS` independently per scheme; until then, Task 17 must only admit whole privilege lists that already declare those privileges |
| AWK-20 | `serviceWorker.register()` on custom URL schemes (`allowServiceWorkers`) | Task 17 10.9.5 probe (2026-12-31) | `navigator.serviceWorker` exists as an object, but `register('/sw.js')` rejects with `TypeError: serviceWorker.register() must be called with a script URL whose protocol is either HTTP or HTTPS` (control `http://127.0.0.1` registered cleanly) | Aqua WebKit allows `serviceWorker.register()` for registered custom schemes that opt into `allowServiceWorkers` |

## Related already-recorded Electron policy differences (not Aqua WebKit bugs)

- **Closing `sendSync` (`stage2.md:540`):** Maintainer approved documenting as `partial` (no `beforeunload`/`unload` delivery parity guarantees).
- **Security-policy differences (`electron/tests/stage2/expected-differences.json`):** Intentional refusals where genuine Electron allows by default — permission requests with no handler (`geolocation`, `notifications`), popups asking for `webviewTag`, and children crossing partitions.
