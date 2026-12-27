# SPI the Electron runtime's prototypes sent

This lists every WebKit SPI selector the stage-0 probes (`electron/tests/probes/`) sent to Aqua WebKit in the 10.9 guest, with the run and the probe line that show it. Runs 51660081497 to 51723460031 ran 9625.2.8.11.9.1. Run 51791824941 ran 9625.2.8.11.9.3, the pin since 2026-12-25 (maintainer). Under the maintainer's 2026-12-24 decision (interfaces design, amendment 2), the runtime may carry one reviewed `objc-api` deviation per SPI selector, each citing its measurement. Every other send must pass strict `drydock-objc` with no exception. A selector listed here is not yet a deviation. It becomes one only when the runtime sends it and the deviation cites the row.

`spi.json` beside this file is the same facts for a program: each selector with the header that declares it, whether that header is public, what the runtime does with it, and its evidence. Drydock's reference data and strict `drydock-objc` can read it (its review's F18). It lists only what the probes sent and what this file names, so **a selector it lacks is unknown, never public**: its `absent` field says so, and Drydock's header-derived list is the authority. `format` changes if its fields do. `electron/tests/content/test_content.py` holds the two files, and the evidence, to each other.

**SPI means not declared in the build's own public headers** (Drydock's definition). Aqua WebKit ships its public headers: `ls /System/Library/Frameworks/WebKit.framework/Versions/A/Headers | wc -l` printed 229 on a 10.9.5 Mac with 9625.2.8.11.9.3 installed, 2026-12-25, and there is no `PrivateHeaders`. There, `grep -l -w` found each selector this file calls public in the header it names, and found none of the SPI ones, nor `_WKWebsiteDataStoreConfiguration`, in any header. That is a word search and not a parse; Drydock's `public.tsv` is the parsed answer when a release carries it. The headers' own names for SPI (`WKWebViewPrivate.h` and the like) are WebKit's source tree's.

The evidence is each run's `ELECTRON-PROBE <json>` lines, from the `on-mavericks` job log of a `Mavergreen/recaulk` Actions run on branch `electron-stage0`. The logs expire after 90 days, so the lines are kept in `evidence/`, with `SHA256SUMS`:

- `evidence/run-51660081497.probe-lines`, at 204895e;
- `evidence/run-51688822113.probe-lines`, at 3301dd4;
- `evidence/run-51700863141.probe-lines`, at cc5a866;
- `evidence/run-51723460031.probe-lines`, at 96a9685;
- `evidence/run-51791824941.probe-lines`, at d20d27e, the one run on 9625.2.8.11.9.3.

Lines are cited as run:line, so `51700863141:6` is line 6 of `evidence/run-51700863141.probe-lines`. `python3 -B electron/tests/probes/verify.py LOG` judges a run's lines. The probes send each SPI selector only after `respondsToSelector:` says the receiver takes it (`takesSPI` and the guards in `probe.m`). Mode `storage` records the SPI selectors it sent in `persistent_named_available.value.spi`.

**No difference between 9625.2.8.11.9.1 and 9625.2.8.11.9.3.** Run 51791824941's three `spi` lists equal those of the 9625.2.8.11.9.1 runs, selector for selector:

| Mode, check | Selectors | 9625.2.8.11.9.3: run 51791824941 | 9625.2.8.11.9.1 |
|---|---|---|---|
| `storage`, `persistent_named_available` | 10 | 51791824941:6 | 51688822113:6, 51700863141:6, 51723460031:6 |
| `storage-named`, `named_store_per_app` | 9 | 51791824941:7 | 51723460031:7 |
| `storage-identified`, `identified_store_per_app` | 7 | 51791824941:8 | 51723460031:8 |

Those modes PASS in run 51791824941 (`default_store_per_app` is recorded there as `unavailable`: bundle B still reads bundle A's cookie), and so do session and sandbox, which send `_webProcessIdentifier` and record no `spi` list. So each row below holds on both releases; its citations are the 9625.2.8.11.9.1 lines.

## Sent by modes that passed

| Selector | Declared in | Sent by | Evidence |
|---|---|---|---|
| `-[WKWebView _close]` | `WKWebViewPrivate.h` | every `WKWebView` mode at teardown: session, bridge-world, context-bridge and sync-path (`closeIsolatedView`), sandbox, storage, storage-named, storage-identified | 51700863141:6, `persistent_named_available.value.spi` lists `-[WKWebView _close]`; the same in 51688822113:6. The `spi` lists of `storage-named` (51723460031:7, `named_store_per_app.value.spi`) and `storage-identified` (51723460031:8, `identified_store_per_app.value.spi`) both list it. Teardown order (handler removed, `_close`, release) is the six rules' rule 1. Earlier measurement: Drydock Phase 2 runs 6–9. |
| `-[WKWebView _webProcessIdentifier]` | `WKWebViewPrivate.h` | session (`renderer`), sandbox (the PID `sandbox_check` asks about, re-read after the queries), storage (`renderer_per_partition`) | 51660081497:2, mode `session`: `renderer` is the WebContent.xpc path, found through `proc_pidpath` of the PID this selector returned. 51700863141:7, mode `sandbox` (`sandboxed: true` with control), and 51700863141:6, mode `storage` (`renderer_per_partition.pids`, seven PIDs; `spi` lists the selector). |

**The runtime will not send `_webProcessIdentifier`** (Drydock's review, F20). Only the probes do, to find the renderer they ask about. `_close` is therefore the one deviation the design expects. An API that needs the renderer's process, such as `WebContents#getOSProcessId`, stays unsupported until a deviation of its own is reviewed.

## Per-app storage: public, with an SPI fallback

`default_store_per_app` in mode `storage` shows that bundle B reads bundle A's cookie from the default store, on 9625.2.8.11.9.1 and 9625.2.8.11.9.3 alike. The maintainer decided (2026-12-25) that per-app storage uses the **public** `+[WKWebsiteDataStore dataStoreForIdentifier:]` (`WKWebsiteDataStore.h`). It is not SPI and takes no deviation.

- Evidence: 51723460031:8, mode `storage-identified`. `identified_store_per_app` holds `available: true`; `cookie`, `local_storage` and `indexed_db` all `absent`; `cookie_jar: "own"`; `b_own` all `present`; control true. 51791824941:8 gave the same values on 9625.2.8.11.9.3.
- The store is kept under `~/Library/WebKit/<bundle-id>/WebsiteDataStore/<uuid>/`, with its own `Cookies/Cookies.binarycookies`.

The named store below is the **fallback**, for a future WebKit pin that lacks `dataStoreForIdentifier:`. Its two selectors would each become a deviation only then, citing these rows.

| Selector | Declared in | Sent by | Evidence |
|---|---|---|---|
| `-[_WKWebsiteDataStoreConfiguration initWithDirectory:]` | `_WKWebsiteDataStoreConfiguration.h` | storage and storage-named, `namedStore()` | 51700863141:6: `persistent_named_available` `{configuration_class, store, second_view, relaunch, on_disk}` all true. `persistent_named_isolated` `{cookie, local_storage, indexed_db}` all `absent` with control true. `spi` lists the selector. Same in 51688822113:6. Across two bundles: 51723460031:7, `named_store_per_app` PASS (`cookie_jar: "own"`, B saw none of A's three, `b_own` all present, control true). |
| `-[WKWebsiteDataStore _initWithConfiguration:]` | `WKWebsiteDataStorePrivate.h` | storage, `namedStore()` | as above |

The class `_WKWebsiteDataStoreConfiguration` is looked up with `NSClassFromString`. `persistent_named_available.value.configuration_class` is true in all four runs of mode `storage`. The lookup is not a send, and `alloc` is a public `NSObject` method. Amendment 2 counts selectors, so neither would be caught by it. If the runtime ever uses the fallback, the class takes a deviation of its own, which covers its lookup and its `alloc`, beside the two for its selectors (Drydock's review, F19).

Where the jar is: 51723460031:7 records `_cookieStorageFile` as `<dir>/Cookies/Cookies.binarycookies`, and A's cookie was found there before B ran.

## Sent only to record where a store keeps its data

These selectors only recorded where a store keeps its data: `paths.a_configured` and `b_configured` in `default_store_per_app` (mode storage), `named_store_per_app` and `identified_store_per_app` (run 51723460031). No verdict rests on them, and nothing in the design needs them.

| Selector | Declared in | Evidence |
|---|---|---|
| `-[WKWebsiteDataStore _configuration]` | `WKWebsiteDataStorePrivate.h` | 51700863141:6, `spi` |
| `-[_WKWebsiteDataStoreConfiguration _cookieStorageFile]` | `_WKWebsiteDataStoreConfiguration.h` | as above. It answered, but no path was recorded for the default store (no string or URL). For the named and identified stores it gave `…/Cookies/Cookies.binarycookies` (run 51723460031). |
| `-[_WKWebsiteDataStoreConfiguration _webStorageDirectory]` | `_WKWebsiteDataStoreConfiguration.h` | as above; `…/<bundle-id>/WebsiteData/LocalStorage` |
| `-[_WKWebsiteDataStoreConfiguration _indexedDBDatabaseDirectory]` | `_WKWebsiteDataStoreConfiguration.h` | as above; `…/<bundle-id>/WebsiteData/IndexedDB` |
| `-[_WKWebsiteDataStoreConfiguration generalStorageDirectory]` | `_WKWebsiteDataStoreConfiguration.h` | as above; `…/<bundle-id>/WebsiteData/Default` |
| `-[_WKWebsiteDataStoreConfiguration networkCacheDirectory]` | `_WKWebsiteDataStoreConfiguration.h` | as above; `~/Library/Caches/<bundle-id>/WebKit/NetworkCache` |

## Implemented, never called

The runtime's `WKUIDelegate` has one private method, which WebKit calls and the runtime never sends. The maintainer approved it on 2026-12-26, and nothing more (not `_tryClose`). No probe sent it, so `spi.json` doesn't list it.

| Selector | Declared in | Implemented by | Evidence |
|---|---|---|---|
| `-[WKUIDelegate _webView:runBeforeUnloadConfirmPanelWithMessage:initiatedByFrame:completionHandler:]` | `WKUIDelegatePrivate.h` | `EHWKView.m`, `EHWKLink` | `electron/tests/unit/wk_bridge.m`, cases `sync_in_beforeunload`, `page_may_stay_open`, `page_may_refuse_to_go`, `app_decides_if_it_stays` and `frame_may_refuse_to_go`, on 10.9.5 with 9625.2.8.11.9.3, 2026-12-26. Without the method the first of them found that the page got no `beforeunload`. |

- **What is lost if WebKit drops it:** pages no longer get `beforeunload`, and so can't prevent a close or a load. Nothing else depends on it.
- It shows no dialog. It is called when the page has prevented its `beforeunload`, and answers what the app decides, perhaps later; without an answer from the app, NO: the page stays.
- WebKit sends no `beforeunload` when the page goes to another site, with the method or without it.

## Private functions the host calls

The host's files call these C functions, which no public header declares. `EHWebKit1*` files are left out: they are WebKit1's, and never go into the core. Found by reading, 2026-12-26: each `extern`, `dlsym` and `CFBundleGetFunctionPointerForName` in `electron/runtime/host/`.

| Function | Library | Called by |
|---|---|---|
| `CGSMainConnectionID` | CoreGraphics | `EHApp.m`, `window.setVibrancy` |
| `CGSSetWindowBackgroundBlurRadius` | CoreGraphics | `EHApp.m`, `window.setVibrancy` |

## Private functions the probes used as instruments

- `sandbox_check` (libsystem_sandbox, found with `dlsym`; its signature comes from WebKit's `Source/WTF/wtf/spi/darwin/SandboxSPI.h`). Mode `sandbox` used it to ask what WebContent may do. The runtime has no need of it.

## Not SPI

Public WebKit API, by the header that declares it in 9625.2.8.11.9.3:

| Selector | Declared in |
|---|---|
| `+[WKWebsiteDataStore dataStoreForIdentifier:]` | `WKWebsiteDataStore.h` |
| `+[WKWebsiteDataStore nonPersistentDataStore]` | `WKWebsiteDataStore.h` |
| `+[WKWebsiteDataStore defaultDataStore]` | `WKWebsiteDataStore.h` |
| `+[WKContentWorld pageWorld]` | `WKContentWorld.h` |
| `+[WKContentWorld worldWithName:]` | `WKContentWorld.h` |
| `-[WKUserScript initWithSource:injectionTime:forMainFrameOnly:inContentWorld:]` | `WKUserScript.h` |
| `-[WKUserContentController addScriptMessageHandlerWithReply:contentWorld:name:]` | `WKUserContentController.h` |
| `-[WKWebView evaluateJavaScript:inFrame:inContentWorld:completionHandler:]` | `WKWebView.h` |
| `-[WKWebViewConfiguration setURLSchemeHandler:forURLScheme:]` | `WKWebViewConfiguration.h` |

So are `websiteDataStore` and its setter, and the `WKUIDelegate` and `WKURLSchemeHandler` methods. They are newer than the 10.9 SDK, so the probes declare them in `electron/tests/probes/wk.h`. `drydock-objc` needs Aqua WebKit's classes in its reference data to resolve them, and Drydock is making that. They take no deviation.
