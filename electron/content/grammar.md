# The interface artifact's grammars and content, `I = 1, C = 0`

Recaulk owns these grammars and Drydock reviews them (interfaces design, "Conformance fixtures"). Drydock agreed the ten files and the four schemas on 2026-12-26. Phases 5 and 6 may replace them only by bumping to `I = 2` before any release. `C = 0` claims no support: every inventory entry in it is `unverified`, and no class in it is enforced.

It answers Drydock's reviews of a619db2 (findings F1 to F20), fb33efa (N1 to N16) and ed409dd (R1 to R6), cited here by number, and its amendment 3. The later reviews' numbers are explained where they are used.

The grammars use ABNF (RFC 5234) with RFC 7405's `%s"…"` for case-sensitive literals. Every id is case-sensitive ASCII and at most 128 bytes. A reader that meets an id the grammar does not produce, or that the pinned content does not define, refuses the whole document (interfaces design, "Unknowns fail closed"). So does one that meets an unknown field, an unknown constraint kind, or an array that isn't in its order ("Arrays", below).

A claim about Electron here was read from Electron's source or from its `electron-api.json` at the tag named, unless it is marked UNVERIFIED. "The table's versions" are the defaults table's at `C = 0`: 9.4.4, 19.1.9, 28.3.3 and 44.12.2.

## The content's files

`I1-C0/` is the content. `build-content.py` writes it from `src/` and from the generated inventory, and nothing in it is edited by hand.

| File | Holds |
|---|---|
| `content.json` | the SHA-256 of every other file, and which one is the defaults table |
| `inventory.json` | the inventory: entries, owners, and the Electron releases they come from |
| `aliases.json` | which member gives an object of which class |
| `preferences.json` | every `webPreferences` name, with its class: `constrained`, `isolation` or `inert` |
| `constraints.json` | the constraint kinds, the kinds of creation, the app-wide and handler records with their types, and the words for where a value came from |
| `classes.json` | the configuration classes, and the kinds of creation that are always refused |
| `runtime.json` | the C++ runtime of the Node with the lowest major in `requirements.json` |
| `requirements.json` | what the runtime asks of the target (WebKit's floor, and each Node it takes) and what it presents to an app |
| `vocabulary.json` | the functions of the runtime's that an adapted file may call. At `C = 0` there is none |
| `defaults-table.json` | a stand-in for Drydock's defaults table, in the format `defaults-table.md` defines |

**Encoding.** Each file is RFC 8785 canonical JSON in UTF-8 with no trailing newline, like the receipt. There are no floats, host paths or timestamps, and every integer is one a double holds exactly.

**Arrays (F8).** RFC 8785 sorts an object's keys but not an array. So each array has an order here, and a reader refuses one that isn't in it:

- **code point:** strings, compared by code point.
- **by a field:** records, by that field's text, compared in the same way.
- **JSON text:** by each element's canonical JSON text, compared by code point, strings included (N12, N14). So `"a"` comes before `false`, `null` and `true`. This is for elements that may be something other than strings, and for records that no one field tells apart.
- **version:** oldest first, by SemVer 2.0.0 precedence. Version ranges come in the order of their versions and don't touch (`electron`, in "The inventory"). In a range, the two ends are a pair and not a set.
- **kept:** the order means what the table says, so no reader sorts it, and only a rule of its file can say which order is right. One does: a row's hooks, `handlers`, are Electron's, in the order it runs them (`defaults-table.md`), and any other order is refused.

In all but the last, no two elements have the same key, which is what they are sorted by: the string, the field, the JSON text or the version. So two records with one `name` are refused, whatever else they hold. These are all the arrays of the ten files:

<!-- arrays -->
| File | Array | Order |
|---|---|---|
| `aliases.json` | `aliases` | by `from` |
| `aliases.json` | `aliases[].via` | kept: what to do, first to last |
| `classes.json` | `always_refused` | code point |
| `classes.json` | `classes` | by `id` |
| `classes.json` | `classes[].creations` | code point |
| `classes.json` | `classes[].fixtures.negative` | code point |
| `classes.json` | `classes[].fixtures.positive` | code point |
| `classes.json` | `classes[].worlds` | code point |
| `classes.json` | a `one-of`'s `values` | JSON text |
| `classes.json` | a `partition`'s `allowed` | code point |
| `classes.json` | a `subset`'s `values` | code point |
| `constraints.json` | `creations` | code point |
| `constraints.json` | `kinds` | by `kind` |
| `constraints.json` | `kinds[].fields` | code point |
| `constraints.json` | `provenance` | code point |
| `defaults-table.json` | `versions` | version, of each row's first range |
| `defaults-table.json` | `versions[].electron` | version |
| `defaults-table.json` | `versions[].preferences` | by `name` |
| `defaults-table.json` | `versions[].preferences[].types` | code point |
| `defaults-table.json` | `versions[].preferences[].when` | kept: tried first to last, and no two have the same `if` |
| `defaults-table.json` | `versions[].preferences[].when[].if` | by `name` |
| `defaults-table.json` | `versions[].preferences[].when[].if[].in` | JSON text |
| `defaults-table.json` | `versions[].after_defaults` | kept: applied first to last |
| `defaults-table.json` | `versions[].after_defaults[].if` | by `name` |
| `defaults-table.json` | `versions[].after_defaults[].if[].in` | JSON text |
| `defaults-table.json` | `versions[].app` | kept: applied first to last. Format 1 has one |
| `defaults-table.json` | `versions[].ignored` | by `name` |
| `defaults-table.json` | `versions[].window_open.features` | code point |
| `defaults-table.json` | `versions[].window_open.handlers` | kept: as Electron runs the hooks |
| `defaults-table.json` | `versions[].window_open.inherit` | by `name` |
| `defaults-table.json` | `versions[].window_open.sources` | kept: for people, in any order |
| `defaults-table.json` | `versions[].link_open.features` | code point |
| `defaults-table.json` | `versions[].link_open.handlers` | kept: as Electron runs the hooks |
| `defaults-table.json` | `versions[].link_open.inherit` | by `name` |
| `defaults-table.json` | `versions[].link_open.sources` | kept: for people, in any order |
| `defaults-table.json` | `versions[].webview.attributes` | by `name` |
| `defaults-table.json` | `versions[].webview.handlers` | kept: as Electron runs the hooks |
| `defaults-table.json` | `versions[].webview.inherit` | by `name` |
| `defaults-table.json` | `versions[].webview.sources` | kept: for people, in any order |
| `inventory.json` | `entries` | by `id` |
| `inventory.json` | `entries[].electron` | version |
| `inventory.json` | `entries[].tests` | code point |
| `inventory.json` | `owners` | by `name` |
| `inventory.json` | `owners[].contexts` | code point |
| `inventory.json` | `releases` | version |
| `preferences.json` | `preferences` | by `name` |
| `preferences.json` | `preferences[].electron` | version |
| `requirements.json` | `capabilities` | by `name` |
| `requirements.json` | `node` | JSON text |
| `requirements.json` | `presentations` | JSON text |
| `requirements.json` | `presentations[].electron` | version |
| `vocabulary.json` | `entries` | by `name` |
| `vocabulary.json` | `entries[].implements` | code point |
| `vocabulary.json` | `entries[].parameters` | kept: as in the call |
| `vocabulary.json` | `entries[].parameters[].types` | code point |
| `vocabulary.json` | `entries[].returns` | code point |
| `vocabulary.json` | `entries[].tests` | code point |
<!-- /arrays -->

`content.json` and `runtime.json` have none. For the receipt and an observation, the schemas give each array's `order` in the same words: `code-point`, `by:NAME`, `json-text` and `kept`. A type `ranges` is in version order.

**The numbers.** `interface` is 1 and `content` is a whole number, and both are the same in every file that has them. `defaults-table.json` has neither: it has its own `format`, and `content.json` pins it by digest. A change to its format or meaning needs a new `format` and a new `I`. A reader refuses any other number, and any file it does not know or does not find.

## What `I = 1` freezes

**The format and meaning of the ten files above, of the receipt and of an observation,** as this document, `defaults-table.md` and the schemas give them. That includes the WebKit floor, the Node facts, the environment presentations and the adaptation vocabulary. A file or a field that these don't have is refused.

**These are closed, and a new one needs a new `I`:** the files and their fields, the schemas' fields, words and rules (but for a rule that says itself how it may change, as `worlds` does), contexts, constraint kinds, the kinds of creation, the kinds of partition, the statuses, provenance words, the app-wide and handler records, the types a preference takes, the words of a defaults-table row, the values every A class has, the names a creation's record must have (`MUST_RECORD`), and which fuses a version's receipt must have (`FUSES`).

**These lists of the reference code are facts about Electron, and may grow within `I = 1`** with a `C` that needs it, so a reader must not take them as frozen: `ALWAYS_INHERITED`, `APP_RECORDS`, `CHANGES`, `GUEST_ATTRIBUTES`, `LAST_BEFORE_20`, `LATER_FUSES`, `REFUSABLE` (the entries, not the kinds), `STRICT_TRUE` and `VALUED_SWITCHES`. An addition must leave every committed `C` valid, with the same answers.

## The schemas

`schemas/` holds one for the receipt, the observation, `requirements.json` and `vocabulary.json`: every field, its type and limits, and every rule, with who holds to it and what happens when it is broken. `schemalib.py` says what their language means, and `receiptlib.py` is the reference reader. Beside them, and part of the interface artifact too:

- `schemas/hfs-names.json`, by which two names are one on a Mac's disk (`hfsnames.py`);
- `webkit-order.json`, the versions of WebKit that are known, oldest first, and examples of ones that have no order. The version is `CFBundleVersion` of `WebKit.framework`:
  - One has an order only if it is of `order`'s `form`: 9 and three more digits, then one or more numbers, each after a full stop and with no leading zero. Any other is unknown, whether or not `unknown` lists it, and a check that needs its order refuses.
  - Two are compared number by number from the left, each as a whole number of any length, and the first that differs decides. A longer version that starts with all of a shorter one is newer, so `9625.2.8.11.9` is older than `9625.2.8.11.9.1`. `webkit_key` is the reference;
- `node-exports/FLOOR.txt`, one for each Node in `requirements.json`: what that release's libnode exports, one name a line, in byte order. The rule `imports` uses it. `make-node-exports.sh` makes it from the released package.

None of these is a file of the content, so `content.json` doesn't name them. **A new `C` that raises a Node's floor, or adds a Node, comes with its list.**

## Common rules

These rules are used by more than one grammar below, and each is defined once (F15).

```abnf
lower-word  = 1*( %x61-7A / DIGIT )
slug        = lower-word *( "-" lower-word )
number      = "0" / %x31-39 *DIGIT
```

## Inventory ids

An inventory entry is one Electron API surface (interfaces seam 4). Its id says which.

```abnf
inventory-id = api-id / event-id / cap-id

api-id       = %s"api:" surface [ "@" context ]
event-id     = %s"event:" ( class-name "#" / module-name "." ) slug [ "@" context ]
cap-id       = %s"cap:" slug [ "@" context ]

surface      = module-name [ "." member ] / class-name [ ( "." / "#" ) member ]
module-name  = %x61-7A *( ALPHA / DIGIT )
class-name   = %x41-5A *( ALPHA / DIGIT )
member       = ALPHA *( ALPHA / DIGIT / "_" )
context      = %s"main" / %s"node" / %s"preload" / %s"renderer" / %s"service-worker" / %s"utility"
             / %s"worker"
```

The module or class before the separator is the id's **owner**.

- **`api:`** is a JavaScript surface.
  - `.` takes a member of a module, or a static member of a class. `#` takes a member of an instance. There is at most one member.
  - Examples: `api:app.quit`, `api:BrowserWindow.fromId`, `api:BrowserWindow#loadURL`, `api:WebContents#findInPage`, `api:Dock#setIcon`, `api:ipcRenderer.sendSync@preload`.
  - An owner alone is the owner itself: `api:app` is the module object, and `api:BrowserWindow` is the class and constructing it.
- **`event:`** is an event Electron emits: `event:WebContents#did-fail-load`, `event:Debugger#message`, `event:app.window-all-closed`.
  - Event ids come only from the content's list (F12). An IPC channel is not an event: `ipcMain.on('my-channel')` is a use of `api:ipcMain.on`. Nor is an event the app emits itself, even on an Electron object.
  - Node's own events, such as `process.on('uncaughtException')`, are not in the inventory, and many of their names do not fit `slug` (F13). The runtime embeds Node, which emits them. The same goes for `EventEmitter`'s own methods where Electron does not document them on the owner.
- **`cap:`** is a property of the runtime that is not one API, or a documented surface that no module or class owns: `cap:partition-memory`, `cap:partition-persist`, `cap:renderer-node-integration`, `cap:window-open`, `cap:drag-regions`, `cap:sync-require@preload`, `cap:sync-require@renderer`.
  - `cap:remote-package` is the finding for an app that requires `@electron/remote`, and `cap:node-keychain` for a Node addon that uses the Keychain.
  - `cap:opaque-electron-use` is a use of Electron that names nothing ("Findings").
  - `cap:service-worker-preload` is a session preload of `type: 'service-worker'`, which the runtime doesn't have at `C = 0`: the call fails, and its finding is `unsupported`, with a note.
  - **Four ids inform:** they say something of the app, and nothing that a runtime can lack. **So their status never gets worse in a later `C`**, and neither do their versions change. Each finding is `unresolved`, with a note.
    - `cap:node-major`: the app's own Node has another major version than the one it is converted for (amendment 9). Only a `no-strict` app has it, because `strict` refuses.
    - `cap:node-minor`: the app's own Node is of the same major and of a later minor version than the lowest release that the runtime takes, so the app may use something that isn't there.
    - `cap:cxx-runtime-relinked`: a Node addon that conversion relinked from 10.9's own C++ library to the runtime's (amendment 4).
    - `cap:node-addon-lookup`: a Node addon that imports `dlopen` or `dlsym`, so its import table may not show all that it uses.
  - `cap:default-permission-grant` is an app that has a page and no permission handler. Electron then approves every request, and the runtime denies it (N16).

### One surface, one spelling (F1)

The owner is the module or class that Electron's documentation lists the member under, never the path the app took to reach it. `aliases.json` maps a path to its class, one step at a time:

| Path the app writes | Alias steps | Id |
|---|---|---|
| `app.dock.setIcon(…)` | `app.dock` is a `Dock` | `api:Dock#setIcon` |
| `win.webContents.session.clearCache()` | `BrowserWindow#webContents` is a `WebContents`, `WebContents#session` is a `Session` | `api:Session#clearCache` |
| `contents.debugger.on('message', …)` | `WebContents#debugger` is a `Debugger` | `event:Debugger#message` |
| `process.parentPort.postMessage(…)` | `process.parentPort` is `parentPort` | `api:parentPort.postMessage` |

An alias record is `{"from", "to", "via"}`. `from` is a `surface`, `to` is an owner, and `via` is what to do to `from`'s value to have a `to`, in order:

- `property`: read it;
- `call`: call it;
- `await`: the result is a promise for it;
- `each`: the result is an array of them;
- `class`: the value is the class itself, as `TouchBar.TouchBarButton` is.

Then:

- Each step taken is a use of its `from` as well: `app.dock.setIcon(…)` uses `api:app.dock` and `api:Dock#setIcon`.
- When `to` is a module, its members take `.`. `WebContents#ipc` is an `ipcMain`, and `Session#protocol` is a `protocol`.
- **Inheritance.** An owner's `extends` names its parent class. An instance member belongs to the nearest class, going up, whose entry covers the app's version. So `setBounds` on a `WebContentsView` is `api:View#setBounds`, and on a `BrowserWindow`, which lists it itself, `api:BrowserWindow#setBounds`.
- `<webview>` is the owner `WebviewTag`, whatever `electron-api.json` calls it (`webviewTag`). Its attributes and its properties are both instance members: `api:WebviewTag#partition@renderer`.
- `process.versions` is one entry. `process.versions.electron` is a use of it.
- A module reached through `remote` is reported as `api:remote@renderer` or `api:remote@preload` alone. It refuses anyway (below).

### Spellings that are refused

`grammar` means the grammar does not produce it. `content` means it parses, and no content defines it.

<!-- rejected -->
| Spelling | Refused by | Write instead |
|---|---|---|
| `api:WebContents#session.clearCache` | grammar | `api:Session#clearCache` |
| `api:BrowserWindow#webContents.session.clearCache` | grammar | `api:Session#clearCache` |
| `event:WebContents#debugger.message` | grammar | `event:Debugger#message` |
| `event:BrowserWindow#webContents.debugger.message` | grammar | `event:Debugger#message` |
| `api:app.dock.setIcon` | grammar | `api:Dock#setIcon` |
| `event:app#ready` | grammar | `event:app.ready` |
| `event:BrowserWindow.closed` | grammar | `event:BrowserWindow#closed` |
| `event:process.uncaughtException` | grammar | none: Node's own |
| `event:ipcMain.my-channel` | content | `api:ipcMain.on` |
| `event:app.mavericks-prepare-update` | content | none: the app's own |
| `api:ipcRenderer.sendSync` | content | `api:ipcRenderer.sendSync@preload` |
| `api:app.quit@main` | content | `api:app.quit` |
| `cap:sync-require` | content | `cap:sync-require@preload` |
| `api:webviewTag.partition` | content | `api:WebviewTag#partition@renderer` |
<!-- /rejected -->

### Contexts (F2, F11)

A context is where the code that uses the surface runs:

- `main`: the main process.
- `preload`: a preload script's world. Under A1 that is the isolated preload world of the main frame.
- `renderer`: the page's own world. It is the same process as `preload`, and sees Electron only with Node integration.
- `service-worker`: a service worker's preload, which Electron has from 35.0.0 (`lib/preload_realm/api/module-list.ts` at v35.0.0).
- `utility`: a process `utilityProcess.fork` started.
- `node`: a process that runs Electron's binary as plain Node: `ELECTRON_RUN_AS_NODE` is set, as `child_process.fork` sets it (`lib/node/init.ts` at v28.3.3). It has Node, asar paths, and a few of Electron's `process` members.
- `worker`: a thread that a script started and that has Node: a web worker or a worklet under `nodeIntegrationInWorker`, or a Node `worker_threads` worker in any process. A web worker with no Node has no Electron, so nothing in it is a use.

`node` and `worker` are defined in `C = 0` because the list of contexts is closed, and adding one later needs `I = 2`. At `C = 0` only `process` has entries in them. Electron's documentation says that none of its built-in modules can be used in a worker (`docs/tutorial/multithreading.md` at v44.12.2), though its worker bundle is built to resolve `electron` to the renderer's modules (`build/webpack/webpack.config.worker.js` at v28.3.3). A use of one there is reported against its owner ("Findings", rule 2). At `C = 0` every class refuses `nodeIntegrationInWorker`. UNVERIFIED: which members a `worker_threads` worker sees, and all of this at run time.

**When an id carries one.** Each owner in `inventory.json` lists its `contexts` and a `bare_context`.

- An id with no `@context` is the surface in its owner's `bare_context`. An id for any other context carries it. The one with `@` and the bare context is not defined, so each surface in each context has one spelling.
- `C = 0` gives an owner a `bare_context` exactly when Electron has it in one context only. Every other owner has null, and all its ids carry a context.
- Every split is decided here, in `C = 0`. An owner's `bare_context` never changes within an `I`. If a later Electron brings `powerMonitor`'s methods to the utility process, their new ids carry `@utility`, and the bare ones still mean `main`.
- For a `cap:` id, no `@context` means the whole app. A `cap:` that has none in `C = 0` never gets one.

**Which contexts Drydock emits.** A use counts once in each context whose entry graph reaches the file, so a bundled module can give several ids. A use in a file that no known entry reaches is `unresolved`, and names candidates in every context ("Findings", rule 3).

### Ids are never removed (F2)

Within an `I`, each `C`'s ids include every earlier `C`'s. An id is never renamed, and never reused for something else. A receipt that names an id stays readable at every later `C`. Withdrawing support changes the entry's `status`. `test_content.py` checks each committed content against the one before it. **The same holds for class ids:** one is never removed, renamed or reused, because receipts name them. A class that is no longer supported loses its fixtures.

## The inventory

An entry's fields are the ones interfaces seam 4 names: `id`, `status`, `electron`, `failure`, `tests`, and `notes` for a `partial` entry and no other. Every entry of `C = 0` is `unverified`, with `failure` `error` and no tests.

**It is the whole surface (F3):** 2436 entries at `C = 0`. `generate-inventory.py` takes the union of every module, class, member and event in `electron-api.json`, which Electron publishes with each release, over the releases `electron-api.pins` names. An API that a later release dropped keeps its entry. `api:remote@renderer`, for one, has the range 4.0.0 up to 14.0.0.

- **The releases:** at `C = 0`, 307 of them, from 4.0.0 to 45.8.2. They are the first stable release of each minor version, the last release of each major version, and 44.12.2. `inventory.json`'s `releases` lists them, and `electron-api.pins` has the SHA-256 of each file.
  - 44.12.2 is Paseo's: `packages/desktop/package.json` at getpaseo/paseo v0.22.4, the version the installed Mavericks Paseo was converted from, has `"electron": "44.12.2"`.
  - 4.0.0 is the first release that does not run on 10.9. `atom/browser/resources/mac/Info.plist` has `LSMinimumSystemVersion` 10.9.0 at v3.1.13 and 10.10.0 at v4.0.0. An app on an earlier one may need no conversion.
  - Checked 2026-12-25: `gh api repos/electron/electron/releases/latest` listed `electron-api.json`, 2097205 bytes, `sha256:d479aa43…`, for v45.8.2; and all 307 downloaded.
- **What those files lack or get wrong** is in `supplement.json`, each item with its source:
  - They flag every owner as main and renderer from 7.0.0 to 9.4.4, `ipcRenderer` and `app` included, while `docs/api/app.md` at v7.0.0 says `Process: Main`. The generator ignores those flags, and takes the next sound release's.
  - They have no entry for modules Electron exports and does not document. Comparing them with the module lists in Electron's source, at the last release of each major version, found `TopLevelWindow`, `View`, `WebContentsView`, `BaseWindow` and `ImageView` (before each was documented), `deprecate`, `deprecations`, `isPromise` and `NavigationController`. `BoxLayout`, `Button`, `LabelButton`, `LayoutManager`, `MdTextButton`, `ResizeArea` and `TextField` are in the source of 4 to 9, behind a build flag that is false at v7.3.3 and v9.4.4, so they have no entry.
  - `remote` is in them, from 4.0.0 to 13.6.9.
  - Documentation pages with no module or class became `cap:` entries.
- **What has no id:** a structure (`electron-api.json`'s `Structure`) is the shape of a value, so its fields belong to the API that takes or gives it. `webPreferences` are the isolation contract's, below.

**`electron`** is the range of original versions the entry matches (F10):

```abnf
version    = number "." number "." number [ "-" prerelease ]
prerelease = pre-id *( "." pre-id )
pre-id     = number / *DIGIT ( ALPHA / "-" ) *( ALPHA / DIGIT / "-" )
```

- It is a list of `["<first version>", "<first version not matched>"]` pairs in version order, not touching. The last pair's end may be null. Versions compare by SemVer 2.0.0 precedence, so `28.0.0-beta.3` comes before `28.0.0`.
- It is a list and not one pair because Electron back-ports APIs. `BrowserWindow#setAccentColor` is in 36.8.0, not in 37.0.0, and in 37.3.0. In `C = 0`, 140 entries have more than one range.
- Each end is a release in the list, so a range is as exact as the list: an API that came in 28.2.3 starts at 28.3.0 here. It is also a range of *documentation*. An API may have worked before it was documented.
- An app version outside an entry's ranges has no such entry. An app version before the first release in `releases`, or after the last, has no entries at all, even where a range ends in null.
- **Between two pinned releases** the answer is the earlier one's. An API back-ported in 28.2.3 reads as missing until 28.3.0, which is the safe direction. One removed between pins reads as present until the next pin.
- **A prerelease of the release that ends a range is inside the range**: `api:remote@renderer` covers `14.0.0-beta.1`. A defaults row that ends at a major release covers that release's betas in the same way. 20.0.0 is the exception: its last two betas have no row (`defaults-table.md`, "A version's row"). The security defaults Drydock compared (`nodeIntegration`, `contextIsolation` and `sandbox`, at tags from 4.2.12 to 44.12.2) only ever moved to the stricter value, so a beta gets the older, weaker default, and is refused and not accepted.
- **Within an `I`, a later `C` may change an entry's ranges.** For the launch check, an app version that falls out of one is a status that got worse.

**`status`**, from best to worst, is `full`, `partial`, `unverified` or `unavailable`, and having no entry for the app's version is worse than all four. A status got worse if the new one comes later in that order. `got_worse` is the reference.

## Findings (F3, N1)

A finding names what the content defines, so that no receipt is refused for the finding's own id. It has either an `id`, or `candidates` with the use's name: `event`, or `member` (null when only the owner is known). `contentlib.py`'s `findings` is the reference.

1. **A use whose owner, member and context are known** names that id.
2. **A use whose owner and context are known and whose member the content does not have**, for the app's version and context, is `unresolved` and names the owner's own id. `app.noSuchThing()` and `app[name]()` both name `api:app`. If the owner is not in that context either, it names the first of the owner's own ids by code point.
   - **If the app's version lacks the owner itself (R2)**, it names `cap:opaque-electron-use`, with the use's `member` or `event`. `utilityProcess.fork()` at 20.0.0 is one, and so is a module this content has never heard of. The analyzer recognized a use, so it is never dropped.
3. **A use whose owner or context cannot be resolved** is `unresolved` with `candidates`: the sorted ids it could be, at the app's version.
   - With no owner, they are every event or member with that name. `contents.on('did-fail-load')` and `w.loadURL(u)` on an untyped receiver are both such uses.
   - With no context, because no known entry reaches the file, every context is tried. `ipcRenderer.send()` there has a candidate for each context `ipcRenderer` is in. With an owner whose member is unknown, the candidates are the owner's own ids.
   - An empty list means that there is no finding, and only here: the owner is unknown, the name is known, every context that applies was tried, and nothing in that Electron has it.
4. **A use that names nothing**, such as `electron[name]()` or the module passed on whole, is `unresolved` and names `cap:opaque-electron-use`.

**An app whose version is outside `releases` has no findings, and `findings` refuses it (R2).** 45.8.3 and 46.0.0-beta.1 are such versions in `C = 0`. An empty answer would read as an app that uses nothing.

These rules start once the analyzer has decided that a receiver may be an Electron object. Many names, such as `close` and `send`, are not Electron's alone, so a receiver it can show is something else, like a socket, is not a use.

**Order (F16).** A refused configuration comes before any inventory status. `cap:renderer-node-integration` reports what the runtime would do for a page with Node; it never makes `nodeIntegration: true` acceptable.

## Classes

A class names the configurations the runtime accepts (interfaces seam 5).

```abnf
class-id   = family generation "-" slug
family     = %s"A" / %s"B"
generation = %x31-39 *DIGIT
```

- `A` is family A: modern isolated configurations, the first release's.
- `B` is reserved for the follow-up family (Node in pages, no context isolation, `remote`, unsandboxed preloads). `C = 0` defines no `B` class.
- App-wide records have no id of their own. They are the `app` section of each class, matched together with it (F14).

### Family A

From the runtime design's table ("Isolation"), which is the authority for what each class accepts:

| Class | Effective preferences | Worlds | Preload |
|---|---|---|---|
| `A1-sandboxed` | `contextIsolation`, `sandbox`, `webSecurity` true; `nodeIntegration`, `nodeIntegrationInSubFrames`, `nodeIntegrationInWorker`, `allowRunningInsecureContent`, `webviewTag` false; `remote` unavailable | the page's, and one isolated one for its preloads | main frame only: Electron's sandboxed preload surface for the original version, derived from its source at that version, with no Node. It may be the creation's, the session's, or both |
| `A2-no-preload` | as A1 | the page's | none, from the creation or from the session |
| `A3-webview-embedder` | as A1, but `webviewTag` true | as A1 | as A1 |

The maintainer accepted A3, and session preloads in A1 and A3, on 2026-12-25.

- **Session preloads.** The runtime runs each frame preload that the app registers for a session in the same isolated world as the creation's own, before it, in the order they were registered, and with the same surface. They run in the main frame only. For Electron 16 to 19 the defaults table takes the sandbox off a page with one, as Electron does, so such a page matches only if the app sets `sandbox` or calls `app.enableSandbox()`.
- **A3 is a window that may hold a `<webview>`.** It does not cover `window-open`. A page can ask for `webviewTag=yes` when its opener has it, and with a session preload such a popup would otherwise match A3. It matches no class, and is refused.
- **A3 says nothing about the guest**, which is a creation of its own. No `C = 0` class lists `webview` and no kind is always refused, so a site that creates one blocks conversion.
- **At `C = 0` neither is enforced.** They have no fixtures there, so nothing converts against them. Those that come must cover session preloads, and for A3 also a window with `webviewTag` true whose popup asks for it and is refused.

**Every A class has A1's values for the first six (N6):** `contextIsolation`, `sandbox` and `webSecurity` true, and `nodeIntegration`, `nodeIntegrationInWorker` and `allowRunningInsecureContent` false. It also takes no `@electron/remote`, and its preload, if it has one, is in a world of its own with the sandboxed surface. A class that covers only `utility-process` has no page, so its `worlds` are not held to this. It fixes `webviewTag` and `nodeIntegrationInSubFrames` to one value each, and its preload's `frames` are `all` exactly where the second is true. The validator refuses any other, so no later `C` can loosen family A by mistake.

Configurations a class does not name are refused, including `contextIsolation` false or `sandbox` false with no preload. They may grant nothing extra, but proving it is family-B work.

### A class record

| Field | Meaning |
|---|---|
| `id` | a `class-id` |
| `creations` | the kinds of creation it covers, at least one (N3) |
| `preferences` | a constraint for each `constrained` preference, other than the four that have a field of their own here |
| `remote` | a constraint on the derived value `remote` |
| `partition` | a constraint on the kind of the page's partition |
| `preload` | null for none; else `frames` (`main`, or `all`: every frame to which Electron gives a preload at the app's version, so not an `about:blank` subframe where Electron gives it none) and `surface` (`sandboxed-for-original-version` or `node`) |
| `worlds` | the script worlds a page has: `page`, `preload`, or `page+preload` for one they share |
| `handlers` | a constraint for each of `navigation`, `permission` and `window_open` |
| `app` | a constraint for each app-wide record |
| `fixtures` | `positive` and `negative`: the test references that back the class. See below |

**What is enforced (N1).** A class is enforced for a kind of creation only if it has a positive and a negative fixture for that kind. Nothing converts against it for any other kind, even one in its `creations`. So a kind that joins an enforced class is not enforced until its own fixtures come. A fixture's `slug` says which kind it is for: it is the kind, or the kind, `-` and more, as in `recaulk:tests/x.js#window-open-asks-webviewtag`. One that names no kind of its class's `creations` is refused. `enforces` is the reference.

`all`, `node` and `page+preload` are used by no `C = 0` class. They are there so that family B needs no `I` bump to say what it is.

**Kinds of creation (N3).** `browser-view`, `browser-window`, `utility-process`, `web-contents-view`, `webview` (a `<webview>`'s guest) and `window-open` (a window a page opened, by script or by a link). A creation's record has its kind, and matches only a class that lists it. At `C = 0`, A1 and A2 list the four that are neither a guest nor a process, and no page of theirs can have a guest, because `webviewTag` is false. A3 lists the same without `window-open`.

**No configuration can fall in two classes (N11).** The validator requires it: two classes must share no kind of creation, or differ in whether there is a preload, or have a constraint each that no value can meet both of.

### Kinds that are always refused

This is Part C of Drydock's amendment 5 (revision 8, approved 2026-12-25).
The maintainer decided on 2026-12-25 to leave the list empty for now.

`classes.json`'s `always_refused` is a sorted list of kinds of creation. The runtime refuses every creation of such a kind, before any hook, process or load. The app sees a failure, and the runtime writes an observation. It is empty in `C = 0`.

- No class may be enforced for a kind in it, and `browser-window` may never be in it.
- **Its inventory entry must be `unavailable`**, so that only `no-strict` converts an app that uses it. The entries are `api:BrowserView`, `api:WebContentsView`, `api:utilityProcess` with `api:utilityProcess.fork`, `api:WebviewTag@preload` with `api:WebviewTag@renderer`, and `cap:window-open`.
- A site of that kind needs no class, and nothing unresolved there blocks.
- **An exempt site stays out of the receipt's recorded set.** The conversion report lists it in full instead, as a finding that says what is lost. So an exempt site never widens what the runtime accepts.
- **A popup of such contents is exempt too.** A `window-open` site is, if its only possible openers are contents of a refused kind, or popups of such contents. The proof starts at the event that delivers the refused contents, `did-attach-webview` for a guest, and grows through `did-create-window`. A cycle of popups that never reaches a refused contents is not exempt.
  - The popup handler serves nothing else. The listener that receives the contents serves no other event and has no other caller, and the object that event is on is known to be a webContents.
  - Every reference to a function that installs the handler is a direct call, with contents proven in this way. If the function is exported, stored or passed on, or the contents come from `fromId` or `getAllWebContents`, the site is not exempt.
  - If the analysis is wrong, the popup matches no record and is refused, or it matches another record, which is resolved and enforced.
- It exempts that kind alone. The embedder of a refused `<webview>` still needs an enforced class that takes `webviewTag: true`.
- When a later `C` takes a kind off the list, its sites are matched like any other. An older receipt has no record of them, so their creations stay refused until the app is converted again.

### Constraints (F5)

A constraint is an object with a `kind`. A new kind needs a new `I`, so these are all of them:

| Kind | Fields | The effective value meets it when |
|---|---|---|
| `any` | | always, an unresolved value included; the runtime honours what the app set |
| `equals` | `value` | it is exactly that boolean or string |
| `none` | | it is false, null or an empty list, and nothing else: the thing is not used |
| `one-of` | `values` | it is one of them: booleans, strings or null, at least one |
| `partition` | `allowed` | the partition's kind is one of them |
| `subset` | `values` | every item the app uses is one of them. An item that is not, beside an unresolved one, fails it |

A boolean record takes `any`, `equals` or `none`, and a record of strings takes `any`, `none` or `subset`. `switches` takes only `none` or `subset` (T3), and `subset` compares its items as "Switches whose names cannot be read" says.

**Partitions.** The kinds are `default`, `memory` and `persist`. A `partition` starting `persist:` is `persist`, another non-empty string is `memory`, and an empty or missing one is `default`. A `session` counts as the partition it came from (`session.fromPartition(…)`, `session.defaultSession`) and wins over `partition`; one from anywhere else is unresolved.

`C = 0` allows `default` and `memory`, which stage 0 measured. It does not allow `persist`: an app would need a second identified store, and run 51723460031 measured only one identifier for each bundle (F9; `../sdk/evidence/run-51723460031.probe-lines`, line 8).

**Handlers.** `navigation` is a listener for `will-navigate`, `will-frame-navigate` or `will-redirect`. `permission` is any of `Session`'s permission handlers: `setPermissionRequestHandler`, `setPermissionCheckHandler`, `setDevicePermissionHandler`, `setDisplayMediaRequestHandler`, `setBluetoothPairingHandler` and `setUSBProtectedClassesHandler`. `window_open` is `setWindowOpenHandler` or a `new-window` listener. At `C = 0` they are `any`, because a permission, navigation or window-open handler can only narrow what a page may do. With no permission handler, the runtime denies. That is the runtime design's rule, and differs from Electron, which approves every request then (`docs/tutorial/security.md` at v44.12.2). What a window-open handler creates is a creation of its own and is matched like any other.

### Every preference is classed (F4, amendment 3)

`preferences.json` lists all `webPreferences` names in those releases, 53 at `C = 0`, with their ranges, and gives each one of three classes:

- **`constrained`:** a class says what it must be.
- **`isolation`:** no class names it, and either its value could weaken isolation, or ignoring its value could (N9). Its effective value must be the one the configuration would have had without setting it.
- **`inert`:** any value. It says only that neither the value, nor ignoring it, gives a page anything more to run, read or reach. Whether the runtime honours it is the inventory's business, in the `notes` of the API that takes it.

At `C = 0`, `javascript`, `images`, `webgl`, `webaudio` and `enableWebSQL` are `isolation` for that second reason: an app that turns one off showed its page with less. `devTools: false` is `inert` there, because it limits the user and not the page. A later `C` may move a name between the classes.

Drydock resolves and records every `constrained` and `isolation` name, and every name whose default differs between versions. A name that the defaults table lists as `ignored` for the app's version has no effect, whatever its value (N6). Any other name the table lacks is `unresolved`, and refused at runtime. That includes names Electron reads and does not document: `web_contents_preferences.cc` at v28.3.3 reads `commandLineSwitches`.

### `remote` (F7, amendment 3)

`remote` is a derived value, `available` or `unavailable`, and every class requires `unavailable`. The defaults table says, for each version, which preference turns the built-in module on. Where one does, `remote` is `available` unless its effective value is exactly false, and unresolved when that value is (N7). Where the version has no such module, it is `unavailable`. Every class of `I = 1` must have `equals` `unavailable` here, and the validator refuses any other (N16). A family-B class that allows `remote` would need amendment 3 changed first.

- `enableRemoteModule` is in Electron's documentation from 4.0.0, the first version that the inventory covers at `C = 0`, to 13.6.9, and its default was true until 10.0.0. So no version there has `remote` with no preference for it.
- From 14.0.0, `remote` comes from the package `@electron/remote`. An app that requires it has the app-wide record `remote_package`, which every class refuses at `C = 0`.
- `enableRemoteModule` true, or unresolved, or `remote_package`, refuses in every mode, with no waiver and no recipe override. On a version that ignores `enableRemoteModule`, it does nothing. That exception is Drydock's amendment 4 (revision 3, approved 2026-12-25). Nothing converts with `remote` removed.

### App-wide records

A configuration has every one of these, and all three handler records. One that lacks any is refused, because a missing record would read as "not used" (N13). For that reason **a new app-wide or handler record needs a new `I`**: every receipt that already exists would lack it, and be refused. The validator compares both lists with its own.

| Record | Type | What it is | `C = 0` |
|---|---|---|---|
| `enable_sandbox` | boolean | `app.enableSandbox()` is called | `any`: it can only turn `sandbox` on |
| `fuses` | strings | every fuse of the original, with its state ("Fuses") | `any`: the runtime honours them as recorded |
| `remote_package` | boolean | the app requires `@electron/remote` | `none` |
| `scheme_privileges` | strings | for each scheme given to `registerSchemesAsPrivileged`, or to one of the calls that 4.x had instead, its whole list of privileges | `subset` of nothing: the runtime enforces none yet |
| `session_preloads` | boolean | a preload for frames is given to any session, by `session.setPreloads` or `registerPreloadScript`. One registered with `type: 'service-worker'` is not in this record, and has a rule of its own (below); one whose `type` cannot be read is unresolved | `any` in A1 and A3, `none` in A2 |
| `switches` | strings | each switch given to `app.commandLine.appendSwitch`, or to `appendArgument` as a switch, as `name=value`. With no value or an empty one it is `name=`, and with a value that cannot be read it is `name` | `subset` of nothing: a switch is refused until it is listed |
| `web_contents_created` | boolean | the app has a `web-contents-created` hook | `any`: the hook runs first, and the result is matched |
| `will_attach_webview` | boolean | the app has a `will-attach-webview` hook | `any`, likewise |

A switch or privilege that cannot be resolved to a name is unresolved, and so is a switch whose name has a `=` in it. An argument given to `appendArgument` that starts with `-` counts as a switch ("Switches whose names cannot be read"), and `removeSwitch` takes none away.

Electron 4.x had `protocol.registerStandardSchemes` and `registerServiceWorkerSchemes`, and `webFrame.registerURLSchemeAsPrivileged` and `registerURLSchemeAsBypassingCSP` (`electron-api.json`, 4.0.0 to 4.2.12). A scheme's item is the union of what they give it.

**Each scheme's privileges are compared whole.** One item of `scheme_privileges` is one scheme's list:

```abnf
scheme-item = %s"built-in" / %s"none" / privilege *( "+" privilege )   ; sorted by code point, none twice
privilege   = 1*ALPHA
```

So a class accepts `codeCache+secure+standard+supportFetchAPI` as one thing, and an app that asked for less is not taken for it. `none` is a scheme with no privileges. `built-in` is any scheme that Chromium or WebKit already handles, such as `https` or `file`, whatever its privileges, and no class may list it. The scheme's own name is dropped: the app chose it.

**No app-wide record is a set of alternatives (G1).** A boolean whose call may not happen is `unresolved`. In a list, what a call that may not happen would add is an item like any other: the class must allow it either way.

**`session_preloads` does not identify the script.** It says only that there is one, so another script, or a second one, is not refused. Each gets the surface and the world that the class gives a preload. Drydock reports the paths it can read as findings, and the runtime writes an observation when a script outside the payload is registered.

**A session preload with `type: 'service-worker'` is not available in `C = 0`.** The call fails with `error`, and an observation, whatever this record says. Its finding is `cap:service-worker-preload`.

### Fuses

```abnf
fuse-item = fuse-name "=" ( %s"on" / %s"off" / %s"removed" )
fuse-name = 1*( %x61-7A / DIGIT / "_" )   ; as in Electron's build/fuses/fuses.json5
```

The converted app no longer has Electron's framework, so the runtime knows only what this record says. **It has every fuse of the app's version, each once, with the state the original's binary has.** These are the fuses of `I = 1`, and the first pinned release that has each:

| Fuse | From |
|---|---|
| `run_as_node` | 12.0.0 |
| `cookie_encryption` | 13.1.0 |
| `node_options` | 15.0.0 |
| `node_cli_inspect` | 15.0.0 |
| `embedded_asar_integrity_validation` | 15.0.0 |
| `only_load_app_from_asar` | 15.0.0 |
| `load_browser_process_specific_v8_snapshot` | 20.3.0 |
| `grant_file_protocol_extra_privileges` | 29.0.0 |
| `wasm_trap_handlers` | 41.0.0 |

- They were read from `build/fuses/fuses.json5` at the 307 releases that `electron-api.pins` has at `C = 0` (`fuses.json` in 12.x). Before 12.0.0 there is no such file, so the record is empty, and the app has its version's fixed behaviour.
- The names are that file's, and not the ones `@electron/fuses` uses, such as `RunAsNode`.
- A record that lacks one of its version's fuses is refused, and so is one that names a fuse its version does not have, or a state that cannot be read.
- **A later `C` may learn of a fuse that this table lacks.** It then names the fuse's stricter state. An older receipt that lacks it is not refused: the runtime takes that state, and writes an observation.
- A class that lists fuses uses the same items.

`check_fuses` is the reference.

### Switches whose names cannot be read

This is Part D of Drydock's amendment 5 (revision 8, approved 2026-12-25).

A class's `switches` has these items:

```abnf
switch-item = switch-name [ "=" *character ]
switch-name = ( %x61-7A / DIGIT ) *( %x61-7A / DIGIT / "-" / "_" )   ; lower case, and no "-" first
```

- **`name` allows every value of that switch, and `name=value` exactly that value**, letter for letter. `name=` allows only no value, or an empty one, which are the same thing to Chromium (`AppendSwitch` in `base/command_line.cc`, at the two versions below).
- **The first `=` ends the name.** The rest is the value, any further `=` included, so `a=b=c` is the switch `a` with the value `b=c`. Chromium splits an argument there too (`IsSwitch`).
- **A repeated switch is checked at each call, by itself.** Each value must be allowed, or the app terminates at the call whose value is not. Values are never joined: with `x=A` and `x=B` listed, the app may give either or both, and not `A,B`. In the record, each different value is an item. Chromium keeps the last value at 83, and at 152 can have a handler that decides (`AppendSwitchNative`), so whoever lists two values must show that they are harmless together.
- A list has no `name` beside a `name=value` of the same switch. `blink-settings`, `disable-blink-features`, `disable-features`, `enable-blink-features`, `enable-features` and `js-flags` may be listed only with a value, because some value of each is known to do harm.
- **A recorded `name` always means that its value could not be read (U2).** If every class the app uses lists that name in some form, `name` or `name=value`, it is `enforced`, with a finding that says the app may stop there: the runtime checks the value at the call. If one does not, it is unsupported and blocks, because every value would be refused.
- **Name and value are the text Electron makes of what the app gives.** `app.commandLine` calls `String(theSwitch)` and `String(value)` in JavaScript, except that a value of `undefined` counts as none (`lib/browser/api/app.ts`, at all four of the table's versions). So `5` is the value `5`, and `null` is the value `null`. An `appendArgument` argument is `String(arg)`. The runtime converts each once, and checks and applies that text. Drydock records a literal in the same way.

An app may take switch names from its environment, as Paseo does from `PASEO_ELECTRON_FLAGS`. The `switches` record then has the switches Drydock could read, and the provenance `enforced` for the rest. With no such provenance, a name that cannot be read is unresolved, and blocks. A switch whose name can be read is always recorded.

- **The runtime checks each switch's name and its value inside `appendSwitch`, before the switch takes effect.** It never checks the name alone. Both must be allowed by the `switches` list of every class that the receipt's sites use, popup and guest classes included, spelled exactly so. `appendSwitch` itself drops a prefix, and at 44.12.2 lowers the case, so `--lang` and `Lang` would work there; here they refuse. For any other name or value, the app terminates at that call with a message that names the switch, and an observation is written. `check_switch` is the reference.
- **`appendArgument` is checked in the same way, for any argument that starts with `-`.** Its name is what follows `--` or `-`, up to the first `=`, and its value is the rest. `check_argument` is the reference.
  - Those are the two prefixes Chromium takes on macOS: `kSwitchPrefixes` is `{"--", "-"}` there in `base/command_line.cc` at 83.0.4103.122 and at 152.0.7977.169, the versions in the `DEPS` of Electron 9.4.4 and 44.12.2. `/` is Windows's alone.
  - `AppendArg` there only adds the text to the argument list, and not to the process's switches. It becomes one where that list is parsed again. Whether Electron ever does that is UNVERIFIED, so the rule takes the strict reading.
  - A bare `-` or `--` is no switch to Chromium, but it has no name on the list, so it refuses as well.
- The constraint stays `subset`, a list of what is allowed. There is no `not-in`: a list of what is not would let through a name that nobody thought of.
- **No tool can tell what is harmless**, so each item needs a person's review and a cited reason. The validator only refuses the six above without a value. The review checks, for every value the item allows, that:
  1. it does not weaken isolation, web security, certificate checks, storage separation or permissions, and opens no debugging port;
  2. it loads no code, starts no program, and redirects no traffic or files;
  3. ignoring the switch is harmless too: it does not turn on a protection the app relies on;
  4. this holds in the main process, the network and workers, and not only in pages;
  5. it holds together with every item already listed, and for every Electron version covered.
- `enforced` is for `switches` and for no other app-wide record.

### Popups whose features cannot be read

This is Part E of Drydock's amendment 5 (revision 8, approved 2026-12-25).

A page can set some preferences of its popup through the feature string of `window.open` (`defaults-table.md`, "Windows a page opened"). Drydock cannot read every such call, and pages from outside the payload have calls it never sees.

- **The recorded set** has the effective values for each call Drydock can read. It always has those for a call with no features (`window_open`) and for a link (`link_open`), each on its own, because the table can give them different values. Each must fall in an enforced class, unless the app's handler certainly denies it.
- The calls it cannot read have the provenance `enforced`, and a finding says that a popup may be refused.
- The runtime works out a popup's effective values after the app's handler has returned. It refuses the popup unless they are in an enforced class and in the recorded set. It compares `constrained` and `isolation` preferences only, so a page's `zoomFactor` does not matter.
- **The kind of creation is part of the match.** A popup matches only `window-open` records, and a guest only `webview` ones.
- This settles only what a feature string can set. An unresolved value from the app's own handler still blocks.

### Matching

Matching is over **effective** values (F6): what Electron itself would have arrived at. `defaults-table.md` says how to compute them from the table alone. Both sides do it from the same pinned table, and `defaultslib.py` is the reference.

A configuration falls in a class when its effective values meet every constraint of the class, its `app` section included; it has a preload or not, as the class says; every `isolation` preference has the value it would have had unset, and its kind is one the class covers. A `constrained` preference that the app's version does not have is met.

**A page has a preload** if its effective `preload` is set, or if `session_preloads` is true (S3). If neither is certain and one is unresolved, so is this. The record is for the whole app, so a page whose own session has no preload counts as having one. So in an app with a session preload no page is in A2.

**Sets and unknowns (F8).** A value may be a bounded set, such as a ternary between two literals, or unresolved. A set stands for one configuration for each member, and with several sets, for each combination. A record is **`refused`** if its kind is always refused, whatever else it has. That word is the matcher's; the receipt's finding is the one for the kind's `unavailable` entry. Otherwise it is:

1. **`unsupported`** if any combination matches no enforced class whatever its unresolved values turn out to be, or if two combinations fall in different classes. This wins over the next.
2. **`unresolved`** if a constraint or an `isolation` preference depends on an unresolved value, or if the creation has keys that are not known, from a spread or a computed object. A key written after the last such spread is known. These rules cover the app-wide records as well: `if (flag) app.enableSandbox()` leaves `sandbox` unresolved, unless it is already true (N8).
3. **`supported`** otherwise: every combination falls in the same enforced class.

It is never `will-adapt`, because no adaptation may touch a configuration. Both `unsupported` and `unresolved` block every mode.

`utilityProcess` creations have no page and no class in `C = 0`, so they are `unsupported`.

**The hook rule (Drydock's amendment 5, revision 8, Part A).** A `<webview>`'s guest is a creation of its own, and it is matched after `will-attach-webview` has run: attributes, then the embedder's values, then the hook. Where every path through the hook either cancels or assigns a value that the ordinary resolver resolves, that value is the guest's, whatever the element said. Different values make a set. A path that does not assign it leaves the value from before the hook. If every path cancels, there is no guest.

It holds only under these conditions (R5), and otherwise the value is unresolved:

1. The listener is on every contents whose recorded values include `webviewTag` true, before it loads anything, and is never removed. The runtime refuses any other contents that has it.
2. Every listener is known. They run in order on one object, so the last assignment wins.
3. Only what the listener does synchronously counts.
4. Every exit counts. A throw that leaves the listener is a cancel, and one it catches is a path without the assignments it skipped.
5. A cancel is a certain call of `event.preventDefault()`.
6. The object is the hook's own `webPreferences`, not passed on, stored or aliased. Replacing the parameter changes nothing.
7. `delete` leaves the preference unset, which gives the version's default and not the embedder's value.
8. Nothing done to `params`, or learned from it, says anything about `webPreferences`.
9. The hook settles `partition` only where the row's `partition` is `preferences`, which is from 20.0.0 (`defaults-table.md`, "Guests").

The rule settles only what the hook assigns. A hook that sets no `isolation` preference, as Paseo's sets none, still leaves the guest `unresolved` when the element's `webpreferences` cannot be read.

### The recorded set

At every creation the runtime works out the effective values, and accepts it only if an enforced class takes it **and** the receipt's recorded set has it (interfaces seam 5). `check_recorded` is the reference.

1. **The class comes first, on the real values**, whatever was recorded. An unknown preference refuses there. The app-wide records are the receipt's, with what the app has done added to two of them:
   - `switches` are the receipt's and those applied so far, each with its real name and value. So one that Drydock could not read counts as what it turned out to be.
   - `enable_sandbox` is true if the receipt says so or the app has called it. Otherwise a page that Electron would sandbox could run without.
   - **The runtime refuses, at the call, a scheme's privileges, a session preload or a use of `@electron/remote` that the receipt doesn't record.** Otherwise a receipt that leaves one out would have the app judged as if it did not do it, and be accepted for more. A scheme's list is compared whole. A session preload recorded as unresolved may come. At `C = 0`, one with `type: 'service-worker'` is refused whatever the receipt says ("App-wide records"). `check_app_use` is the reference. Switches have their own check at the call ("Switches whose names cannot be read").
2. **The creation then matches one record as a whole**, of the same kind, and never part of one and part of another. Each recorded value has its provenance ("Where a value came from"). Where a record holds several values for a preference, any of them will do. A branch that leaves a preference unset, as in `flag ? {plugins: false} : {}`, is a record of its own, so that the default there keeps its provenance.
3. It compares every `constrained` and `isolation` preference that the app's version has. `inert` ones are not compared, and one that is `inert` by now is passed over in an older record.
4. **A recorded unresolved value matches any value, if the class accepts it unresolved.** That is so for a preference or a partition with the constraint `any`, and for `preload` where the class has one and `session_preloads` is true. In any other class such a record matches nothing. "`session_preloads` is true" is about the receipt's app-wide record, and not the state at that moment, so a window opened before the app registers its session preload is treated like any other.
   - **A value recorded as `default(…)` also matches where the table decides that preference at run time too (C2)**, whatever the table now says. So a later `C` may correct a default and no app has to be converted again. The class has already taken the real value. A value that the app, its page or a hook gives must equal the recorded one, and a record that says `explicit` is never met by a default that differs. This is not for `partition` and `preload`, which are always compared. Without that exception a `session` object would get through: it leaves `partition` itself unset, so its store would count as the table's.
   - **C2 covers a corrected default, and not a corrected rule that overrides what the app set.** At 9.4.4 with `sandbox` true, `after_defaults` turns an app's `nativeWindowOpen: false` into true. If a later `C` adds or removes such a rule, an app that set the value is refused until it is converted again. It fails safe.
5. **`partition` and `session` are one thing, the name of the store**: `""` for the default one, or the partition's exact text.
   - A `partition` of null or `undefined` is as if it were missing, so `""`.
   - The name belongs to the session object, however the app got hold of it. `contents.session` has the name of the store it came from.
   - A session that came neither from `fromPartition` nor from the default one has no name, and refuses, even beside a record that is unresolved.
   - A popup is compared by the store it really gets, which is its opener's where the row's `session` is `opener`, and not by what its handler asked for.
6. **`preload` is compared as a path relative to the payload**, after symbolic links and `..` are resolved. It starts with the payload's root, `app`, `app.asar` or `app.asar.unpacked`, as in `app.asar/dist/preload.js`, and is relative to the directory that holds them. The root that is written is the first of these, by code point, whose directory holds the file, however deep. So where `app` is a link to `app.asar/lib`, the file `app.asar/lib/k.js` is `app/k.js`. The path is resolved, and spelled as in the converted payload, as the disk gives the names, but **at a creation, names are compared as the same in NFC:** two are one name if their NFC is the same. A receipt's are NFC, and HFS+ gives them back decomposed: `é`, `ṩ` and a Hangul syllable, measured on 10.9.5 on 2026-12-26, which in NFC were what had been written. For other names that is UNVERIFIED. This is about a name from the disk. When a receipt is read, its preload is compared with the paths in `files.outputs` as they are spelled, with nothing converted (`receipt-schema.json`, rule `paths`). The runtime loads the file it compared. A preload outside the payload refuses, even where the record is unresolved or has none. `payload_path` is the reference.
   - This is the `preload` preference only. A session preload may be anywhere: `electron-log` 5.4.3 writes its own into `userData` when it does not find its file, as when it is bundled (`src/main/initialize.js`). Drydock cannot read one outside the payload, so it reports a finding at conversion, which does not block.
7. **A record that lacks one of these names is refused**, if the app's version has it and the current `C` compares it: `partition`, `preload`, `webviewTag`, `sandbox`, `contextIsolation`, `webSecurity`, `allowRunningInsecureContent`, `nodeIntegration`, `nodeIntegrationInSubFrames`, `nodeIntegrationInWorker`. The list is frozen for `I = 1`. The class alone decides any other name that the record lacks, with an observation. That is an older receipt, from before a `C` moved the name out of `inert`. A record with a name that `preferences.json` lacks is refused, and so is one with `session`, which is recorded as the partition.

### Where a value came from

A receipt records each preference, and each `<webview>` attribute, with where its value came from:

```abnf
provenance = %s"explicit" / %s"unresolved" / %s"enforced" / %s"default(" version ")"
```

- `explicit`: the app's code or its page decided it, at the creation or in a hook. Where a record holds several values for a preference, the app gives every one of them. A branch that leaves it to the table is a record of its own ("The recorded set", rule 2).
  - A value that a popup copies from what the app set on its opener is `explicit` too. That is where `base` is `opener`, as at 9.4.4. A value that an `inherit` rule gives is the table's, whoever set it on the opener.
- `default(version)`: the defaults table did, for that version. This includes what the table inherits, forces, or sets from an app-wide record.
- `unresolved`: the analyzer could not tell.
- `enforced` (Drydock's amendment 5, revision 8, Parts B, D and E): it is for a guest's attribute that is recorded as absent (B), for switches ("Switches whose names cannot be read", D), and for popups ("Popups whose features cannot be read", E), and for nothing else. For an attribute, Drydock's census of the embedder's code found no definite use of it, and the runtime makes that true.

Nothing else can be said within `I = 1`, and nothing else is needed: a value comes from the app, from the table, or from neither, and in the last case it is unknown or enforced.

**The attributes** are the ones the row's `webview` lists, and `webpreferences`. The receipt has every one of them, with one of these values:

- null for an absent one, true for a flag that is there, and any other's text;
- **several known values** (S1): an array of them, at least two, sorted by their JSON text, with null in it if the attribute may be absent. Its provenance is `explicit`. The guest is worked out for each value. Each combination has a record of its own, because a preference that one value sets can be the table's with another, as when the attribute is absent. So independent attributes multiply the records;
- **one that cannot be read** (S1): null, with the provenance `unresolved`. It says that neither its presence nor its text is known. Conversion blocks only if a guest preference is still unresolved after the hook, under a class that needs it resolved. Paseo's `partition`, which it computes, is an example.

Presence follows the attribute's `value` kind: a flag is present even when it is empty, as `plugins=""` is, and any other only when it is not empty.

**What the runtime does with them**, for every guest and in every mode:

1. It checks the request to attach and never the element, takes the request once, and applies exactly what it checked. The request is not trusted. It has every one of these keys: the attributes above, `allowpopups`, `httpreferrer`, `src` and `useragent`, and the element's `instanceId`. `instanceId` is a whole number, the flags are booleans, and the rest are strings. A missing key, any other key and any other type refuse the guest.
2. Before `will-attach-webview`, it refuses the guest if one of those attributes is present and the receipt records it as absent. One that is `unresolved`, or has null among its values, may be there or not, and step 3 is what checks its effect. The app sees a failure, and the runtime writes an observation that names the attribute, if it is in the list, and never its value. `check_guest_attributes` is the reference for these two.
3. As the last listener returns, it copies the preferences, matches that copy as at every creation, and makes the guest from the same copy. An unknown key refuses, except `disablePopups`. Electron sets that one itself from `allowpopups`, before the hook (`makeWebPreferences` in `guest-view-manager`, at all four of the table's versions). The runtime does the same, and follows the hook if the hook changes it.
4. Each time the element is connected is a new attach, checked in full.

`allowpopups`, `httpreferrer`, `src` and `useragent` set no preference, so having one is never a reason to refuse.

## Test references

An entry's `tests` and a class's `fixtures` hold these:

```abnf
test-ref = test-id [ "@" %s"sha256:" 64lower-hex ]
test-id  = side ":" path "#" slug
side     = %s"drydock" / %s"recaulk"
path     = segment *( "/" segment )
segment  = 1*( ALPHA / DIGIT / "." / "_" / "-" )   ; not "." or ".."
lower-hex = DIGIT / %x61-66
```

`path` is the test's file from its repository's root, and `slug` names the check in it. Each side resolves only its own ids, and checks the other's syntax. A test that runs in a lane outside CI carries the SHA-256 of its archived evidence.

## The C++ runtime (amendment 3, and amendment 4, revision 3)

Amendment 3 has the runtime refuse when this "differs". Amendment 4 (revision 3, approved 2026-12-25) replaces that with the check below: the same product, and at least `min_version`.

A receipt's `requirements.node` has `cxx_runtime` for every addon that links a C++ runtime, whether or not it uses N-API. A pure-C addon has none.

The identifier is a Mavergreen product's name, because the product is the library and its ABI: `libcxx22` is LLVM 22's `libc++.1.dylib` and `libc++abi.1.dylib`, with libc++'s ABI version 1. A library with another ABI would be another product. node24's `share/node/embedding.json` already gives it in this form.

- **In the receipt**, `cxx_runtime` is `{"min_version": "<release>", "product": "libcxx22"}`, `embedding.json`'s object unchanged. `min_version` is the lowest release the addon may run on. An addon that links 10.9's own `/usr/lib/libc++.1.dylib` has `{"product": "system"}`.
- **The runtime reports** `{"product": "libcxx22", "version": "<release as loaded>"}`. The library does not hold its release, so the runtime:
  - finds the image that Node's own library is bound to, for example with `dladdr` on a libc++ symbol taken from there. It never looks for a file name, because WebKit loads a `libc++.1.dylib` of its own;
  - reads `product` and `version` from the `mavergreen.plist` in the prefix that holds that image's real path. If that file is missing or unreadable, it refuses. It never reads a fixed path instead.
- **The runtime refuses at launch** unless the products are the same and its `version` is at least `min_version`. It does not ask for equal versions: that would need a reconversion for each libcxx22 release.
- **An addon with no `cxx_runtime` is checked too.** Before the runtime loads it, it reads the load commands of the addon, and of the payload's libraries that it loads. If any names libc++, libc++abi or libstdc++, the runtime refuses the addon. `check_addon_links` is the reference.
  - libc++abi counts by itself: Mavericks Paseo's `pty.node` links it and no libc++.
  - The limit: a C++ library linked in statically does not show in load commands. Refusing that is Drydock's part, at conversion.
- A release is `X.Y.Z-mavericks.N`, exactly four numbers, compared number by number.

`runtime.json` holds the same `cxx_runtime` as the item of `requirements.json`'s `node` with the lowest major, and moves only with it. At `C = 0` that is node24's, `22.1.8-mavericks.50`, the lowest release its libnode package takes (its session's findings, 2026-12-25). **With two Nodes, `runtime.json` is about the one with the lowest major alone.** For an app, the `cxx_runtime` that counts is that of the item it is converted for, and then of the Node it runs on (`requirements-schema.json`, the rules `nodes`, `installed` and `chosen`).

## Storage

Each app's default partition is a store of its own, from the public `+[WKWebsiteDataStore dataStoreForIdentifier:]` (maintainer, 2026-12-25). It is an invariant of seam 2 and not a class. The identifier comes from the bundle identifier and the partition's name, never from a host path, so it survives a `C` bump.

## Open

- Which of Electron's own modules work in a `worker`, if a family-B class ever accepts `nodeIntegrationInWorker`.
- Which switches and scheme privileges the runtime can honour. Each one measured joins its `subset` in a later `C`.
- **Not decided:** `persist` partitions, once two identifiers in one bundle are measured.
- A class for `utilityProcess`.
- **Not decided:** a class A4 for a guest whose preload runs in every frame, and which classes list the kind `webview`. The format holds them already: `test_defaults.py` has test-only ones, and `C = 0` has none.
- **Not decided:** `partition` `any`, which Drydock will propose as its amendment 6.
- **`session: null`.** Electron goes on to `partition`, as if `session` were missing (`electron_api_web_contents.cc` at all four of the table's versions). The table says `unresolved`, so no `C = 0` class takes such a window, and under `partition` `any` it would convert and then be refused at run time. A later `C` can say `unset`.
- **`"persist:"` with no name** is Electron's default store (`Session::FromPartition`, at the same four versions). Here it is a store of its own, with the name `persist:`. A later `C` or amendment 6 settles it.
