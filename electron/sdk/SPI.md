# SPI the Electron runtime's prototypes sent

This lists every WebKit SPI selector the stage-0 probes (`electron/tests/probes/`) sent to Aqua WebKit 9625.2.8.11.9.1 in the 10.9 guest, with the run and the probe line that show it. Under the maintainer's 2026-12-24 decision (interfaces design, amendment 2), the runtime may carry one reviewed `objc-api` deviation per SPI selector, each citing its measurement. Every other send must pass strict `drydock-objc` with no exception. A selector listed here is not yet a deviation. It becomes one only when the runtime sends it and the deviation cites the row.

Each probe line cited here is an `ELECTRON-PROBE <json>` line in the `on-mavericks` job log of `Mavergreen/recaulk` Actions run 51688822113 (branch `electron-stage0` at 3301dd4) or 51700863141 (at cc5a866). Lines are cited by mode and job-log timestamp. `python3 -B electron/tests/probes/verify.py LOG` judges them. The probes send each SPI selector only after `respondsToSelector:` says the receiver takes it (`takesSPI` and the guards in `probe.m`). Mode `storage` records the SPI selectors it sent in `persistent_named_available.value.spi`.

## Sent by modes that passed

| Selector | Declared in | Sent by | Evidence |
|---|---|---|---|
| `-[WKWebView _close]` | `WKWebViewPrivate.h` | every `WKWebView` mode at teardown: session, bridge-world, context-bridge and sync-path (`closeIsolatedView`), sandbox, storage | run 51700863141, `storage` line at 01:55:16.04Z, `persistent_named_available.value.spi` lists `-[WKWebView _close]`; the same in run 51688822113 at 00:15:07.58Z. Teardown order (handler removed, `_close`, release) is the six rules' rule 1. Earlier measurement: Drydock Phase 2 runs 6–9. |
| `-[WKWebView _webProcessIdentifier]` | `WKWebViewPrivate.h` | session (`renderer`), sandbox (the PID `sandbox_check` asks about, re-read after the queries), storage (`renderer_per_partition`) | run 51660081497, `session` line at 20:51:41.34Z: `renderer` is the WebContent.xpc path, found through `proc_pidpath` of the PID this selector returned. Run 51700863141: `sandbox` line at 01:55:16.68Z (`sandboxed: true` with control) and `storage` line at 01:55:16.04Z (`renderer_per_partition.pids`, seven PIDs; `spi` lists the selector). |

## Sent by checks that passed inside the failing mode `storage`

Mode `storage` FAILS on `default_store_per_app` (bundle B reads bundle A's cookie from the default store). Its named-store checks pass. If the maintainer chooses a named store per app as the fix, the runtime needs these two selectors.

| Selector | Declared in | Sent by | Evidence |
|---|---|---|---|
| `-[_WKWebsiteDataStoreConfiguration initWithDirectory:]` | `_WKWebsiteDataStoreConfiguration.h` | storage, `namedStore()` | run 51700863141, `storage` line at 01:55:16.04Z: `persistent_named_available` `{configuration_class, store, second_view, relaunch, on_disk}` all true. `persistent_named_isolated` `{cookie, local_storage, indexed_db}` all `absent` with control true. `spi` lists the selector. Same in run 51688822113 at 00:15:07.58Z. |
| `-[WKWebsiteDataStore _initWithConfiguration:]` | `WKWebsiteDataStorePrivate.h` | storage, `namedStore()` | as above |

The class `_WKWebsiteDataStoreConfiguration` is looked up with `NSClassFromString`. `persistent_named_available.value.configuration_class` is true in both runs. The lookup is not a send. `alloc` goes to a public `NSObject` method on that class.

Not measured: whether two bundles with named stores at their own directories are apart, and where a named store keeps its cookie jar on .9.1. The probe found no jar file under the store's directory at its scan, although the cookie was read again after a relaunch.

## Sent only for diagnosis of the failing check

These selectors only recorded where the default store keeps its data (`default_store_per_app.value.paths.a_configured` and `b_configured`). No verdict rests on them, and nothing in the design needs them.

| Selector | Declared in | Evidence |
|---|---|---|
| `-[WKWebsiteDataStore _configuration]` | `WKWebsiteDataStorePrivate.h` | run 51700863141, `storage` line at 01:55:16.04Z, `spi` |
| `-[_WKWebsiteDataStoreConfiguration _cookieStorageFile]` | `_WKWebsiteDataStoreConfiguration.h` | as above. It answered, but no path was recorded for the default store (no string or URL). |
| `-[_WKWebsiteDataStoreConfiguration _webStorageDirectory]` | `_WKWebsiteDataStoreConfiguration.h` | as above; `…/<bundle-id>/WebsiteData/LocalStorage` |
| `-[_WKWebsiteDataStoreConfiguration _indexedDBDatabaseDirectory]` | `_WKWebsiteDataStoreConfiguration.h` | as above; `…/<bundle-id>/WebsiteData/IndexedDB` |
| `-[_WKWebsiteDataStoreConfiguration generalStorageDirectory]` | `_WKWebsiteDataStoreConfiguration.h` | as above; `…/<bundle-id>/WebsiteData/Default` |
| `-[_WKWebsiteDataStoreConfiguration networkCacheDirectory]` | `_WKWebsiteDataStoreConfiguration.h` | as above; `~/Library/Caches/<bundle-id>/WebKit/NetworkCache` |

## Private functions the probes used as instruments

- `sandbox_check` (libsystem_sandbox, found with `dlsym`; its signature comes from WebKit's `Source/WTF/wtf/spi/darwin/SandboxSPI.h`). Mode `sandbox` used it to ask what WebContent may do. The runtime has no need of it.

## Not SPI

`WKContentWorld`, `WKUserScript`'s `initWithSource:injectionTime:forMainFrameOnly:inContentWorld:`, `addScriptMessageHandlerWithReply:contentWorld:name:`, `evaluateJavaScript:inFrame:inContentWorld:completionHandler:`, `+[WKContentWorld pageWorld]`, `setURLSchemeHandler:forURLScheme:`, `+nonPersistentDataStore`, `+defaultDataStore`, `setWebsiteDataStore:`, and the `WKUIDelegate` and `WKURLSchemeHandler` methods are public WebKit API. They are newer than the 10.9 SDK, so the probes declare them in `electron/tests/probes/wk.h`. `drydock-objc` needs Aqua WebKit's classes in its reference data to resolve them, and Drydock owes that. They take no deviation.
