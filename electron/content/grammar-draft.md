# Draft grammars for the interface artifact `I = 1, C = 0`

Provisional. Recaulk owns these grammars and Drydock reviews them (interfaces design, "Conformance fixtures": "The draft artifact (`I = 1`, `C = 0`) holds a provisional id grammar and class grammar, so these fixtures can be written now"). Phases 5 and 6 may replace them only by bumping to `I = 2` before any release. `C = 0` claims no support: every inventory entry in it is `unverified`, and no class in it is enforced.

The grammars use ABNF (RFC 5234) with RFC 7405's `%s"…"` for case-sensitive literals. A plain quoted literal in RFC 5234 matches either case, so every literal here is written `%s`. Every id is case-sensitive ASCII and at most 128 bytes. A reader that meets an id the grammar does not produce, or that the pinned content does not define, refuses the whole document (interfaces design, "Unknowns fail closed").

The stage-0 results cited below come from guest runs on Aqua WebKit 9625.2.8.11.9.1. The probes' pin has since moved to 9625.2.8.11.9.3 (maintainer, 2026-12-25), and the first guest run on it, Recaulk run 51791824941, passed every probe mode.

## Inventory ids

An inventory entry is one Electron API surface (interfaces seam 4). Its id says which surface.

```abnf
inventory-id = api-id / event-id / cap-id

api-id   = %s"api:" path [ "@" context ]
event-id = %s"event:" event-path event-name [ "@" context ]
cap-id   = %s"cap:" slug [ "@" context ]

path       = js-name *( "." js-name ) [ "#" js-name *( "." js-name ) ]
event-path = js-name *( "." js-name ) ( "." / "#" )
           / js-name *( "." js-name ) "#" js-name *( "." js-name ) "."

js-name    = ALPHA *( ALPHA / DIGIT / "_" )
event-name = lower-word *( "-" lower-word )
slug       = lower-word *( "-" lower-word )
lower-word = 1*( %x61-7A / DIGIT )
context    = %s"main" / %s"renderer" / %s"preload" / %s"utility"
```

Meaning:

- **`api:`**: a JavaScript surface, written as Electron's documentation names it.
  - The first `js-name` is an Electron module (`app`, `ipcRenderer`, `contextBridge`) or class (`BrowserWindow`, `WebContents`).
  - `.` takes a member of the module object or a static member of the class.
  - `#` takes an instance member. The grammar allows at most one.
  - Examples: `api:ipcRenderer.sendSync`, `api:contextBridge.exposeInMainWorld`, `api:BrowserWindow#loadURL`, `api:WebContents#findInPage`, `api:app.dock.setIcon`.
- **`event:`**: an event Electron emits. The emitter is written as in `api:`, and the last segment is the event's own (kebab-case) name. Examples: `event:WebContents#did-fail-load`, `event:app.window-all-closed`.
- **`cap:`**: a capability that is not one API but a property of the runtime. Examples, from the three entries interfaces seam 4 asks for and stage 0's partitions:
  - `cap:renderer-node-integration`;
  - `cap:sync-require`: synchronous `require` in a preload or in a `nodeIntegration` renderer, as seam 4 names it. Where the two need different statuses, they become `cap:sync-require@preload` and `cap:sync-require@renderer`;
  - `cap:partition-memory`;
  - `cap:partition-persist`.
- **`@context`**: the process the surface is in, where Electron's semantics differ by process. An example is `api:process.versions@preload`, the sandboxed preload's subset, beside `api:process.versions@main`.
  - One `C` may not define the same id both with and without a context.

Rules:

- An id is stable within an `I`. It is never renamed and never reused for other semantics. Withdrawing support changes the entry's `status`, not its id.
- `ipcRenderer.sendSync` is `api:ipcRenderer.sendSync`. Stage 0 found one synchronous mechanism that passed on Aqua WebKit 9625.2.8.11.9.1 (`prompt()`, Recaulk run 51700863141). The entry stays `unverified` until stage 2's tests back it.

Each entry has the fields interfaces seam 4 names, unchanged here:

- `id`;
- `status` (`full`, `partial`, `unavailable`, `unverified`);
- `electron`;
- `failure` (`absent`, `degrade`, `error`, `terminate`);
- `notes`;
- `tests`.

Proposed for `electron`: a two-element array, `["<first version>", "<first version not matched>"]` or `["<first version>", null]`. Both are dotted Electron release numbers as strings, with no floats (as the receipt's encoding requires).

## Classes

A class names the configurations the runtime accepts (interfaces seam 5). Its id says which family it belongs to.

```abnf
class-id   = family generation "-" slug
family     = %s"A" / %s"B"
generation = %x31-39 *DIGIT
slug       = lower-word *( "-" lower-word )
lower-word = 1*( %x61-7A / DIGIT )
```

- `A` is family A: modern isolated configurations, the first release's.
- `B` is reserved for the follow-up family (Node in pages, no context isolation, `remote`, unsandboxed preloads). `C = 0` defines no `B` class, so the grammar can name one later without an `I` bump to the id syntax.

### Family A in `C = 0`

The spec's table (`.superpowers/specs/2026-12-24-electron-runtime-design.md`, "Isolation"), exactly:

| Class | Preferences after defaults | Worlds and injection | Preload |
|---|---|---|---|
| `A1-sandboxed` | `contextIsolation` true; `sandbox` true; `nodeIntegration`, `nodeIntegrationInSubFrames`, `nodeIntegrationInWorker` false; `webSecurity` true; `allowRunningInsecureContent` false; `webviewTag` false; `enableRemoteModule` false or absent for the version | page world plus one isolated preload world; preload in the main frame only | Electron's sandboxed preload surface **for the original version**, derived from Electron's source at that version (`electron` with `contextBridge`, `ipcRenderer`, `webFrame`, `crashReporter`, `nativeImage`, `webUtils` where the version has them; `events`, `timers`, `url`; the `Buffer`, `process`-subset, `setImmediate`/`clearImmediate` globals), with no Node. `require('contextBridge')` fails, as in Electron |
| `A2-no-preload` | as A1, no preload | page world only | none |

Configurations a class does not name are refused, including `contextIsolation` false or `sandbox` false with no preload. They may grant nothing extra, but proving it is family-B work, so they are recorded, not accepted. A version whose sandboxed preload had `remote` (before Electron 10, while `enableRemoteModule` defaulted true) and an app that leaves it on is refused, never accepted with `remote` removed.

### A class record

The same two classes, as the content would carry them (JSON, encoded like the receipt, RFC 8785):

```json
[
  {
    "fixtures": {"negative": [], "positive": []},
    "id": "A1-sandboxed",
    "preferences": {
      "allowRunningInsecureContent": false,
      "contextIsolation": true,
      "enableRemoteModule": "false-or-absent",
      "nodeIntegration": false,
      "nodeIntegrationInSubFrames": false,
      "nodeIntegrationInWorker": false,
      "sandbox": true,
      "webSecurity": true,
      "webviewTag": false
    },
    "preload": {"frames": "main", "surface": "sandboxed-for-original-version"},
    "worlds": ["page", "preload"]
  },
  {
    "fixtures": {"negative": [], "positive": []},
    "id": "A2-no-preload",
    "preferences": {
      "allowRunningInsecureContent": false,
      "contextIsolation": true,
      "enableRemoteModule": "false-or-absent",
      "nodeIntegration": false,
      "nodeIntegrationInSubFrames": false,
      "nodeIntegrationInWorker": false,
      "sandbox": true,
      "webSecurity": true,
      "webviewTag": false
    },
    "preload": null,
    "worlds": ["page"]
  }
]
```

Fields:

- `id`: a `class-id`.
- `preferences`: Electron `webPreferences` names, spelled as Electron spells them. Each takes one constraint, which the resolved value must meet after Drydock's defaults table has filled what the creation omitted:
  - `true` or `false`: the resolved value is exactly that boolean.
  - `"false-or-absent"`: the resolved value is false, or the original version has no such preference.
- `worlds`: the script worlds a page of this class has.
  - `"page"`: the page's own world.
  - `"preload"`: one isolated world for the preload, apart from the page's.
  - `"page+preload"` (no `C = 0` class uses it) would say the preload and the page share one world, which is `contextIsolation` false. The family-B follow-up needs to say it ("Must not foreclose").
- `preload`:
  - `null` means the configuration has no preload, and a configuration with one does not match.
  - Otherwise, an object:
    - `frames`: `"main"` for the main frame only, or `"all"`, which no `C = 0` class uses;
    - `surface`: what the preload world provides. `"sandboxed-for-original-version"` is Electron's sandboxed preload surface derived from the original version's source, with no Node, as the table says. `"node"` (unused in `C = 0`) would be a preload with Node, which is `sandbox` false, family B.
- `fixtures`: the test ids of the class's positive and negative fixtures. They are empty in `C = 0`. A class with no fixtures is not enforced, and nothing converts against it. Stage 2 fills them.

Matching:

- A configuration falls in a class when it meets every preference constraint the class lists and its preload matches `preload`.
- Matching is closed, as the spec says ("Configurations a class does not name are refused"). A configuration record that carries a preference the class does not list, with a value other than Electron's default for the original version, does not match.
- Interfaces seam 5 also resolves `partition`, permission handlers and navigation handlers. The spec's table names none of them, so under `C = 0` a creation that sets any of them does not match A1 or A2. Open question 5 asks how the classes should name them.
- Drydock's seam-5 rule still applies before matching: an `unresolved` value that affects isolation blocks.
- If no class matches, the configuration is refused.

## Open for Drydock's review

1. **App-wide records.** Interfaces seam 5 asks that app-wide records fall in a class too. The runtime design lists family A's first app-wide rules:
   - fuses as the original recorded them;
   - no `app.enableSandbox()` requirement beyond A1's;
   - no weakening switches;
   - no `session.setPreloads`;
   - `registerSchemesAsPrivileged` only for schemes the runtime enforces;
   - the `web-contents-created` and `will-attach-webview` hooks checked;
   - permissions denied with no handler.

   This draft gives them no id or record shape yet. It proposes either a separate `app-class-id` (for example `A-app`) or an `app` section in each class.
2. **Test ids.** Entries' `tests` and classes' `fixtures` need a test-id grammar that both sides' drift checks can resolve. None is proposed here.
3. **`@context`.** Is a per-process context needed in `I = 1`, or can every surface whose semantics differ by process be split by `api:` path alone?
4. **Per-app storage.** Stage 0 found that the default data store does not keep cookies apart between bundle identifiers on Aqua WebKit 9625.2.8.11.9.1 (Recaulk runs 51700863141 and 51723460031, mode `storage`, check `default_store_per_app`). The maintainer decided (2026-12-25) that each app gets its own store from the public `+[WKWebsiteDataStore dataStoreForIdentifier:]`, which in run 51723460031 (mode `storage-identified`) kept two bundles' cookies, localStorage and IndexedDB apart, each bundle with a different identifier. This is a seam-2 invariant, not a class, and it does not change these grammars.
5. **Preferences the table does not name.** `partition`, permission handlers and navigation handlers are resolved per creation by seam 5, but the A1/A2 table does not name them, so closed matching refuses any creation that sets them. Should the classes list them, with constraints the runtime enforces? For example: any `partition`, on the intent that each app's partitions are stores of that app's own. That intent is UNVERIFIED: run 51723460031 measured only one identifier per bundle, and handlers honoured, with permissions denied when there is no handler.
