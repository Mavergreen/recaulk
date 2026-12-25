# SPI the Electron runtime's prototypes sent

This lists every WebKit SPI selector the stage-0 probes (`electron/tests/probes/`) sent to Aqua WebKit in the 10.9 guest, with the run and the probe line that show it. Runs 51660081497 to 51723460031 ran 9625.2.8.11.9.1. Run 51791824941 ran 9625.2.8.11.9.3, the pin since 2026-12-25 (maintainer). Under the maintainer's 2026-12-24 decision (interfaces design, amendment 2), the runtime may carry one reviewed `objc-api` deviation per SPI selector, each citing its measurement. Every other send must pass strict `drydock-objc` with no exception. A selector listed here is not yet a deviation. It becomes one only when the runtime sends it and the deviation cites the row.

Each probe line cited here is an `ELECTRON-PROBE <json>` line in the `on-mavericks` job log of a `Mavergreen/recaulk` Actions run on branch `electron-stage0`:

- 51660081497 at 204895e;
- 51688822113 at 3301dd4;
- 51700863141 at cc5a866;
- 51723460031 at 96a9685;
- 51791824941 at d20d27e, the one run on 9625.2.8.11.9.3.

Lines are cited by mode and job-log timestamp. `python3 -B electron/tests/probes/verify.py LOG` judges them. The probes send each SPI selector only after `respondsToSelector:` says the receiver takes it (`takesSPI` and the guards in `probe.m`). Mode `storage` records the SPI selectors it sent in `persistent_named_available.value.spi`.

**No difference between 9625.2.8.11.9.1 and 9625.2.8.11.9.3.** Run 51791824941's three `spi` lists equal those of the 9625.2.8.11.9.1 runs, selector for selector:

| Mode, check | Selectors | 9625.2.8.11.9.3: run 51791824941 | 9625.2.8.11.9.1 |
|---|---|---|---|
| `storage`, `persistent_named_available` | 10 | 13:54:58.30Z | 51688822113, 51700863141, 51723460031 |
| `storage-named`, `named_store_per_app` | 9 | 13:55:12.00Z | 51723460031 |
| `storage-identified`, `identified_store_per_app` | 7 | 13:55:25.77Z | 51723460031 |

Those modes PASS in run 51791824941 (`default_store_per_app` is recorded there as `unavailable`: bundle B still reads bundle A's cookie), and so do session and sandbox, which send `_webProcessIdentifier` and record no `spi` list. So each row below holds on both releases; its timestamps are the 9625.2.8.11.9.1 lines.

## Sent by modes that passed

| Selector | Declared in | Sent by | Evidence |
|---|---|---|---|
| `-[WKWebView _close]` | `WKWebViewPrivate.h` | every `WKWebView` mode at teardown: session, bridge-world, context-bridge and sync-path (`closeIsolatedView`), sandbox, storage, storage-named, storage-identified | run 51700863141, `storage` line at 01:55:16.04Z, `persistent_named_available.value.spi` lists `-[WKWebView _close]`; the same in run 51688822113 at 00:15:07.58Z. Run 51723460031: the `spi` lists of `storage-named` (05:19:03.70Z, `named_store_per_app.value.spi`) and `storage-identified` (05:19:17.31Z, `identified_store_per_app.value.spi`) both list it. Teardown order (handler removed, `_close`, release) is the six rules' rule 1. Earlier measurement: Drydock Phase 2 runs 6–9. |
| `-[WKWebView _webProcessIdentifier]` | `WKWebViewPrivate.h` | session (`renderer`), sandbox (the PID `sandbox_check` asks about, re-read after the queries), storage (`renderer_per_partition`) | run 51660081497, `session` line at 20:51:41.34Z: `renderer` is the WebContent.xpc path, found through `proc_pidpath` of the PID this selector returned. Run 51700863141: `sandbox` line at 01:55:16.68Z (`sandboxed: true` with control) and `storage` line at 01:55:16.04Z (`renderer_per_partition.pids`, seven PIDs; `spi` lists the selector). |

## Per-app storage: public, with an SPI fallback

`default_store_per_app` in mode `storage` shows that bundle B reads bundle A's cookie from the default store, on 9625.2.8.11.9.1 and 9625.2.8.11.9.3 alike. The maintainer decided (2026-12-25) that per-app storage uses the **public** `+[WKWebsiteDataStore dataStoreForIdentifier:]` (`WKWebsiteDataStore.h`). It is not SPI and takes no deviation.

- Evidence: run 51723460031, `storage-identified` line at 05:19:17.31Z. `identified_store_per_app` holds `available: true`; `cookie`, `local_storage` and `indexed_db` all `absent`; `cookie_jar: "own"`; `b_own` all `present`; control true. Run 51791824941, line at 13:55:25.77Z, gave the same values on 9625.2.8.11.9.3.
- The store is kept under `~/Library/WebKit/<bundle-id>/WebsiteDataStore/<uuid>/`, with its own `Cookies/Cookies.binarycookies`.

The named store below is the **fallback**, for a future WebKit pin that lacks `dataStoreForIdentifier:`. Its two selectors would each become a deviation only then, citing these rows.

| Selector | Declared in | Sent by | Evidence |
|---|---|---|---|
| `-[_WKWebsiteDataStoreConfiguration initWithDirectory:]` | `_WKWebsiteDataStoreConfiguration.h` | storage and storage-named, `namedStore()` | run 51700863141, `storage` line at 01:55:16.04Z: `persistent_named_available` `{configuration_class, store, second_view, relaunch, on_disk}` all true. `persistent_named_isolated` `{cookie, local_storage, indexed_db}` all `absent` with control true. `spi` lists the selector. Same in run 51688822113 at 00:15:07.58Z. Across two bundles: run 51723460031, `storage-named` line at 05:19:03.70Z, `named_store_per_app` PASS (`cookie_jar: "own"`, B saw none of A's three, `b_own` all present, control true). |
| `-[WKWebsiteDataStore _initWithConfiguration:]` | `WKWebsiteDataStorePrivate.h` | storage, `namedStore()` | as above |

The class `_WKWebsiteDataStoreConfiguration` is looked up with `NSClassFromString`. `persistent_named_available.value.configuration_class` is true in all four runs of mode `storage`. The lookup is not a send. `alloc` goes to a public `NSObject` method on that class.

Where the jar is: run 51723460031's `storage-named` line records `_cookieStorageFile` as `<dir>/Cookies/Cookies.binarycookies`, and A's cookie was found there before B ran.

## Sent only to record where a store keeps its data

These selectors only recorded where a store keeps its data: `paths.a_configured` and `b_configured` in `default_store_per_app` (mode storage), `named_store_per_app` and `identified_store_per_app` (run 51723460031). No verdict rests on them, and nothing in the design needs them.

| Selector | Declared in | Evidence |
|---|---|---|
| `-[WKWebsiteDataStore _configuration]` | `WKWebsiteDataStorePrivate.h` | run 51700863141, `storage` line at 01:55:16.04Z, `spi` |
| `-[_WKWebsiteDataStoreConfiguration _cookieStorageFile]` | `_WKWebsiteDataStoreConfiguration.h` | as above. It answered, but no path was recorded for the default store (no string or URL). For the named and identified stores it gave `…/Cookies/Cookies.binarycookies` (run 51723460031). |
| `-[_WKWebsiteDataStoreConfiguration _webStorageDirectory]` | `_WKWebsiteDataStoreConfiguration.h` | as above; `…/<bundle-id>/WebsiteData/LocalStorage` |
| `-[_WKWebsiteDataStoreConfiguration _indexedDBDatabaseDirectory]` | `_WKWebsiteDataStoreConfiguration.h` | as above; `…/<bundle-id>/WebsiteData/IndexedDB` |
| `-[_WKWebsiteDataStoreConfiguration generalStorageDirectory]` | `_WKWebsiteDataStoreConfiguration.h` | as above; `…/<bundle-id>/WebsiteData/Default` |
| `-[_WKWebsiteDataStoreConfiguration networkCacheDirectory]` | `_WKWebsiteDataStoreConfiguration.h` | as above; `~/Library/Caches/<bundle-id>/WebKit/NetworkCache` |

## Private functions the probes used as instruments

- `sandbox_check` (libsystem_sandbox, found with `dlsym`; its signature comes from WebKit's `Source/WTF/wtf/spi/darwin/SandboxSPI.h`). Mode `sandbox` used it to ask what WebContent may do. The runtime has no need of it.

## Not SPI

`WKContentWorld`, `WKUserScript`'s `initWithSource:injectionTime:forMainFrameOnly:inContentWorld:`, `addScriptMessageHandlerWithReply:contentWorld:name:`, `evaluateJavaScript:inFrame:inContentWorld:completionHandler:`, `+[WKContentWorld pageWorld]`, `setURLSchemeHandler:forURLScheme:`, `+nonPersistentDataStore`, `+defaultDataStore`, `+dataStoreForIdentifier:`, `setWebsiteDataStore:`, and the `WKUIDelegate` and `WKURLSchemeHandler` methods are public WebKit API. They are newer than the 10.9 SDK, so the probes declare them in `electron/tests/probes/wk.h`. `drydock-objc` needs Aqua WebKit's classes in its reference data to resolve them, and Drydock owes that. They take no deviation.
