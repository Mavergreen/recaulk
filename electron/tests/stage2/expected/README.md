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

`stores` at 44.12.2 gave its whole answer and then never ended, in run 51949593053 too: Electron was still running after 40 s, with nothing left to do but quit. Why isn't known. `never_ended` in `questions.json` declares it, and `test_slugs.py` holds the record to that. A question that is cut short before its last line is INCOMPLETE. It is declared as `cut_short`, or goes on awaiting a run: `awaits_a_run`, everywhere or for that record, and then its answer is kept and not believed.

## Blank popups

Run [52160476272](https://github.com/Mavergreen/recaulk/actions/runs/52160476272) recorded
`questions.blank-popup.notes` with `python3 -B electron/tests/stage2/run_fixtures.py --record` on macOS.
The opener requested each child separately. The table gives milliseconds from the request to
`did-finish-load` in this sample. These are observations, not deadlines.

| Electron | URL omitted | Empty string | `about:blank` | HTTP control |
|---|---:|---:|---:|---:|
| 28.3.3 | 30 | 22 | 22 | 39 |
| 44.12.2 | 28 | 20 | 34 | 41 |

Each child reported `did-start-loading`, `did-navigate`, `dom-ready`, `did-finish-load` and
`did-stop-loading`, in that order. Each had stopped loading by the end of the observation.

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
| `endings`, `boxes`, `starts`: "still running after ... ms" | The fixture ended the app then. That a dialog held it is inferred: nobody looked at the screen. The box that doesn't wait had a `signal`; one without wasn't asked. What comes after somebody answers it wasn't asked. |
| `boxes` at 28.3.3: the page said nothing | The page never got as far as asking. That `sendSync` isn't answered meanwhile shows at 44.12.2 alone. |
| `senders`: "the window destroyed" | Asked in the turn that destroyed it, when even `isDestroyed()` was false. It says nothing of later turns. |
| `guests`: "no hook, though a plain guest after it had one" | `will-attach-webview` didn't come. Why, and what the guest then is, wasn't asked. |
| `stores`: "there before any cookie: true" | The other cases had already used those partitions. |
| `stores`: a cookie of `persist:Name` is there for `persist:name` | The second session was first asked after the first had written its file. Whether one that is open sees a later write wasn't asked. |
| `downloads`: "no file" | None at the path that was set. Whether a partial one is left elsewhere wasn't looked for. |
| `page-objects`: `isTrusted: false` | A script made every Event that was asked. One of a person's wasn't. |
| `unloads`: "no gesture", for `close` | Electron itself counts a gesture before it closes a window (read in its source), so a page may stop that though nobody touched it. Its `the page had a gesture` was read before the close. |
| `unloads`: `beforeunload came: 0`, for `loadURL` | The promise was rejected before the page's beacon arrived. `will-prevent-unload` and the page's staying show that the event came. |
| `unloads`, everywhere | The pages were of one site. A page that leaves for another wasn't asked. |
| `link-clicks` at 28.3.3: a name, and `windows made: 0` or another port | Another case's window had that name, and Electron 28 loads the address there: it keeps one list of names for the whole app (read: guest-window-manager.ts). The handler was asked all the same. 44.12.2 has no such list. |
| `endings` at 28.3.3: "a timer ran", after `process.exit` in a window's `close` | It ran in run 52016099374 and not in 51949593053. Which comes first is a race. |
| `moves-on`: `its` | It is the first page's promise. It rejects if the next page begins to load before the first has finished, which `did-finish-load` before `did-start-navigation` tells. |
| `open-throws`, `open-no-action`: `heard` | It has what Node and the page's console said. What Chromium itself writes to stderr isn't heard. The security warning and the deprecation of `console-message`'s arguments are of the asking. |
| `link-clicks`: `the window had to be shown` | False in every case: a hidden window takes clicks. |
| `link-clicks`: "a gesture", for `click()` | It is `executeJavaScript(code, true)`. Only `sendInputEvent` makes a trusted click. |
| `loads`: "a page whose script moves on" resolves | That page waited for nothing, so it was done first. `moves-on` asks about others. |
| `nodes`: `NODE_OPTIONS` with `--no-warnings` kept | The app isn't packaged. A packaged one keeps fewer options (read in the source, not run). |
| `defaults-seen`: `javascript: other` failed | A page without JavaScript can't answer. That it can't is the answer. |
| Ports, process ids, tokens, handles, clock ticks | That run's. |

Every window had `show: false`, and Electron ran with a mock keychain, on arm64.

## What a green result says nothing of

The questions `defaults`, `popups` and the like hold the content's defaults table against what a page shows. Some defaults no question shows, so no record speaks for or against them:

`accessibleTitle`, `additionalArguments`, `affinity`, `defaultFontFamily`, `devTools`, `disableBlinkFeatures`, `disableDialogs`, `disableHtmlFullscreenWindowResize`, `enableBlinkFeatures`, `enableRemoteModule`, `focusOnNavigation`, `imageAnimationPolicy`, `nativeWindowOpen`, `navigateOnDragDrop`, `safeDialogs`, `safeDialogsMessage`, `scrollBounce`, `spellcheck`, `transparent`, `v8CacheOptions`, `worldSafeExecuteJavaScript`, `zoomMode`.

These are asked by comparison in `defaults-seen`: left out, written out as the table has it, and otherwise. Where the last two look the same on the runner, the record says nothing of them either, and `python3 table_answers.py RECORD` names them:

`autoplayPolicy`, `backgroundThrottling`, `enableDeprecatedPaste`, `enablePreferredSizeMode`, `enableWebSQL`, `experimentalFeatures`, `images`, `javascript`, `minimumFontSize`, `offscreen`, `plugins`, `textAreasAreResizable`, `webgl`.

In runs 51949593053 and 52016099374 that was `backgroundThrottling` and `plugins` at both releases, `enableWebSQL` and `webgl` at 28.3.3, and `enableDeprecatedPaste` at 44.12.2.

## Measured HTTP targets

[Run 52860262319, attempt 2](https://github.com/Mavergreen/recaulk/actions/runs/52860262319/attempts/2)
recorded the fixtures at `cf31d5e` with `run_fixtures.py --record`.
In each of the three classes on both versions, the HTTP interface URL
matched the destination and reported an insecure context. Plain HTTP
executed the script and read the response. The protected HTTPS page
did neither. Disabling protection restored both requests. All six
visible permission controls reached the handler and reported error 1.

Run C uses dotted localhost for its own HTTP target. Both runners must
prove their target is insecure. The guest still has to pass its own
checks. These records describe genuine Electron only.

In this sample, `questions.blank-popup.notes` gave the following
`did-finish-load` times in milliseconds.

| Electron | URL omitted | Empty string | `about:blank` | HTTP control |
|---|---:|---:|---:|---:|
| 28.3.3 | 39 | 37 | 34 | 51 |
| 44.12.2 | 46 | 56 | 46 | 87 |

The 44.12.2 stores question again gave its answer and remained running
after 40 seconds.
