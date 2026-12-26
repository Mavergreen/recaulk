# Genuine Electron's answers

`<version>.json` is what the fixtures and questions of this directory's parent heard from that Electron, and
`<version>-fuse-off.json` what copies of it said, each with one fuse off and all others as they were:

| Copy without | Questions |
|---|---|
| `grant_file_protocol_extra_privileges` (`file`) | `fetch-file` |
| `node_options` | `nodes` |
| `node_cli_inspect` (`inspect`) | `signals` |

Each such record names its fuse in `fuse_off` and has the copy's states in `fuses`.
`source.json` says which run the records are from. `take_records.py` writes them; nobody edits them.

`fixtures-since.json` names the fixtures that changed after that run, and why the answers still hold.

`stores` is INCOMPLETE at 44.12.2, and stays so here, because that is what the run said: Electron was still running after 40 s. Every answer had come by then, the same ones as 28.3.3 has. `cut_short` in `questions.json` declares it, and `test_slugs.py` holds the record to that.

## Not Electron's behaviour

Some answers come from how they were asked. Don't build anything on these:

| Answer | Why it isn't Electron's |
|---|---|
| `secure: true` for an `http:` page | The page is on 127.0.0.1, which counts as secure. An ordinary `http:` page isn't: see `ordinary-http`. |
| `bridge`: `buffer` from the page, "throws ... reading 'from'" | The page has no `Buffer`, so the fixture failed to make one. The bridge was never asked. |
| `clone`, `bridge`: `sharedBuffer`, "this world has none" | The page isn't cross-origin isolated, so there was none to send. Only the app's side was asked. |
| `Electron Helper`, `Electron Helper (Renderer)`, the app's directory in `argv` | The app isn't packaged. A packaged one has helpers of its own name and no such argument (inferred). |
| The security warning on the console | It says itself that a packaged app doesn't show it. |
| Offsets of a `Buffer`, such as 21328 of 65536 | A place in Node's pool, different each time. That the whole pool's `ArrayBuffer` arrives does hold. |
| "an insecure image: refused", with the protection out too | Chromium probably asks for it by `https:`, which that server doesn't speak (inferred). |
| Geolocation `granted` | Electron's state alone. Whether a page gets a position is also macOS's decision, and wasn't asked. |
| `getSystemVersion`, the feature lists in `argv` | That Mac's and that build's. |
| `endings`, `boxes`, `starts`: "still running after ... ms" | The fixture ended the app then. That a dialog held it is inferred: nobody looked at the screen. What comes after somebody answers it wasn't asked. |
| `boxes` at 28.3.3: the page said nothing | The page never got as far as asking. That `sendSync` isn't answered meanwhile shows at 44.12.2 alone. |
| `senders`: "the window destroyed" | Asked in the turn that destroyed it, when even `isDestroyed()` was false. It says nothing of later turns. |
| `guests`: "no hook, though a plain guest after it had one" | `will-attach-webview` didn't come. Why, and what the guest then is, wasn't asked. |
| `stores`: "there before any cookie: true" | The other cases had already used those partitions. |
| `nodes`: `NODE_OPTIONS` with `--no-warnings` kept | The app isn't packaged. A packaged one keeps fewer options (read in the source, not run). |
| `defaults-seen`: `javascript: other` failed | A page without JavaScript can't answer. That it can't is the answer. |
| Ports, process ids, tokens, handles, clock ticks | That run's. |

Every window had `show: false`, and Electron ran with a mock keychain, on arm64.

## What a green result says nothing of

The questions `defaults`, `popups` and the like hold the content's defaults table against what a page shows. Some defaults no question shows, so no record speaks for or against them:

`accessibleTitle`, `additionalArguments`, `affinity`, `defaultFontFamily`, `devTools`, `disableBlinkFeatures`, `disableDialogs`, `disableHtmlFullscreenWindowResize`, `enableBlinkFeatures`, `enableRemoteModule`, `focusOnNavigation`, `imageAnimationPolicy`, `nativeWindowOpen`, `navigateOnDragDrop`, `safeDialogs`, `safeDialogsMessage`, `scrollBounce`, `spellcheck`, `transparent`, `v8CacheOptions`, `worldSafeExecuteJavaScript`, `zoomMode`.

These are asked by comparison in `defaults-seen`: left out, written out as the table has it, and otherwise. Where the last two look the same on the runner, the record says nothing of them either, and `python3 table_answers.py RECORD` names them:

`autoplayPolicy`, `backgroundThrottling`, `enableDeprecatedPaste`, `enablePreferredSizeMode`, `enableWebSQL`, `experimentalFeatures`, `images`, `javascript`, `minimumFontSize`, `offscreen`, `plugins`, `textAreasAreResizable`, `webgl`.

In run 51949593053 that was `backgroundThrottling` and `plugins` at both releases, `enableWebSQL` and `webgl` at 28.3.3, and `enableDeprecatedPaste` at 44.12.2.
