# The defaults table, format 1

The defaults table says what a page's preferences are when the app did not set them, for each original Electron version (interfaces seam 5). Drydock owns the real table and publishes it as an artifact. Recaulk's content names it and pins it by digest (`content.json`'s `defaults_table`). Recaulk defines the format, here, because its runtime must compute a configuration's effective values from the table alone.

`I1-C0/defaults-table.json` is a **stand-in** (`"stand_in": true`), built from `src/defaults-table.json`. At `C = 0` it has four versions: 9.4.4, for amendment 3's fixtures; 19.1.9, where a preload turns the sandbox off; 28.3.3, the version upstream's host presents as its own; and 44.12.2, Paseo's. Each row covers that one release and claims nothing about its neighbours.

`defaultslib.py` is the reference: `validate` checks a table, `effective`, `child` and `guest` compute from it, and `classify` matches the result. `electron/tests/content/test_defaults.py` tests them.

Every claim about Electron here was read from its source at the tag named, and none was run.

## Encoding

RFC 8785 canonical JSON, like the rest of the content: no floats, sets sorted, unknown fields refused. Versions and ranges are `grammar.md`'s, compared by SemVer 2.0.0 precedence.

| Top-level field | Meaning |
|---|---|
| `format` | `1` |
| `stand_in` | `true` for Recaulk's stand-in, `false` for Drydock's table |
| `sources` | the documents the rows cite |
| `versions` | one row for each group of versions, in version order; no version is in two |

A version no row covers has no defaults. Its configurations are refused.

## A version's row

| Field | Meaning |
|---|---|
| `electron` | the ranges the row covers, all on one side of each change below |
| `preferences` | the `webPreferences` names that those versions read, sorted by `name` |
| `ignored` | the names they do not read, `{"name", "source"}`, sorted by `name` |
| `after_defaults` | what Electron changes once the defaults are filled in |
| `app` | what an app-wide call changes |
| `remote` | `preference`: the one that turns the built-in `remote` module on, or null where there is none; and `source` |
| `window_open` | what a window that script opened gets |
| `link_open` | what a window gets when a link opened it with no script, as a modifier-click does |
| `webview` | what a `<webview>`'s guest gets |

**A preference** is `{"default", "name", "null", "source", "types", "when"}`.

- `types` is the sorted set of the types it takes: `boolean`, `list`, `number`, `object`, `string`. A session is an `object`.
- `default` is a boolean, an integer or a string of one of its types. It is null for "no value", which no preference that takes a boolean may have.
- `null` says what an explicit null or `undefined` does (R4): `unset` is as if the app had not set it, `false` is false and is for a boolean only, and `unresolved` is not known. The stand-in has `unresolved` everywhere but for `partition`, because none of this was run.
  - `partition` is `unset`, by reading. `options.Get("partition", &partition)` fails for any value that is not a string, because gin's converter to `std::string` takes strings alone, and the default session is then used (`electron_api_web_contents.cc` at v9.4.4, v19.1.9, v28.3.3 and v44.12.2, and `gin/converter.cc` at the Chromium version in the `DEPS` of each).
- `when` is a list of conditional defaults, `{"default", "if", "source"}`, tried in order. The first that holds replaces `default`. No two have the same `if`.
- An `if` is a set of `{"in", "name"}`, sorted by `name`, and holds when each named preference's value is one of its `in`. So "or" is two items of `when`. `in` is sorted by JSON text (`grammar.md`, "Arrays"), and each value is of the preference's types, or null for "not set". A condition reads the value after its own default, and conditions may not form a cycle.
  - **The `name` may also be a boolean app-wide record (S2)**, and `in` then has booleans. The names cannot collide: each such record's has an underscore, and no preference's does.

**One row, one behaviour (S4).** Electron changed what a row must say at 16.0.0, 20.0.0 and 22.0.0. Each range of a row, from its start to its end, must be on the same side of all three. At 16.0.0 and 22.0.0 a range ends at the release and never at a prerelease of it, so the rows before it cover its prereleases, as in `grammar.md`, "The inventory".

**20.0.0-beta.12 and later prereleases of 20.0.0 have no row, so an app on one is refused (U1).** They already have 20.0.0's hook order (`webview`'s `partition`) and still have 19's sandbox rule, so neither row is right about them. A row below 20.0.0 ends at or before `20.0.0-beta.12`, as `[19.1.9, 20.0.0-beta.12)` does, and the next starts at 20.0.0. The validator refuses one that ends at 20.0.0. `createGuest` was read at beta.11, beta.12, beta.13 and 20.0.0.

**The names.** Every name that `preferences.json` has for the row's versions is in `preferences` or in `ignored`, and none may come or go inside a range.

**Ignored names (N6).** `enableRemoteModule`, `nativeWindowOpen` and others stay in apps long after Electron stopped reading them. A documented name can be ignored too: v44.12.2 documents `enableWebSQL` and does not read it. `check-defaults-sources.py` fails if the version's `web_contents_preferences.cc` mentions an ignored name.

`after_defaults` items are `{"if", "set", "source"}`, and apply in order, over explicit values too. `app` items have a record's name as `if`. Format 1 has exactly one, `enable_sandbox`, and it sets `sandbox` to true.

## Effective values

This needs the app-wide records `enable_sandbox` and `session_preloads`, each true, false or unresolved, for a window a page opened and for a guest as well. **One that is missing refuses (S2).** It is never read as "not used".

In this order:

1. Take each preference the app set explicitly.
   - An `ignored` name has no effect. Any other name the row lacks refuses.
   - **A value that is not of the preference's types is unresolved** (N7). For null and `undefined`, the preference's `null` decides. What Electron does with one changed between versions: v9.4.4 uses the default for a boolean, and v28.3.3 converts the value, so `sandbox: undefined` is false there.
   - A `preload` that is not an absolute path is not set. Electron logs an error and has no preload, at all four versions. The path here is the one the app computes at run time, as with `path.join(__dirname, …)`.
2. Fill in each other one from its first `when` that holds, or else its `default`.
3. Apply `after_defaults`.
4. Apply `app` for each app-wide record that is set. **If the record is unresolved, what it sets is unresolved too**, unless it has that value already (N8).
5. Derive `remote` and the partition's kind, as `grammar.md` says. A `session` whose partition is not known makes the kind unresolved (R3).

If a condition depends on an unresolved value, so does what it decides. A set of values stands for one configuration for each, app-wide records included. One of a set's values may be "not set", as in `flag ? {preload} : {}`.

What the source says, for the stand-in's versions:

- **`sandbox`** defaults to false at v9.4.4. At v28.3.3 and v44.12.2 it defaults to true, unless `nodeIntegration` *or* `nodeIntegrationInWorker` is true (`web_contents_preferences.cc`). Electron's documentation names only the first.
  - **At v19.1.9 a preload turns it off as well (N10).** So does a session preload (S2). The row says it inverted: false, and true when both Node names are false, `preload` is null and `session_preloads` is false. An explicit `sandbox: true` still wins.
  - Drydock read `web_contents_preferences.cc` at all 239 tags from v15.0.0 to v20.3.12. Both preload terms are in every one from v16.0.0-alpha.1 to v20.0.0-beta.13, and in no other. So the validator requires both in a row from 16.0.0 up to 20.0.0, which covers 20.0.0's prereleases too, as far as they have a row. A row copied from 28's would accept an unsandboxed app.
  - Electron asks the page's own session, and the record is for the whole app. Where only some sessions have a preload, the table refuses more than it must.
- **`allowRunningInsecureContent`** defaults to true when `webSecurity` is false, in all four.
- **`nativeWindowOpen`** is forced on by `sandbox` at v9.4.4, whatever the app set.
- **`app.enableSandbox()`** turns `sandbox` on in all four, over an explicit false.

A command-line switch can change these too. No row says how, because every class refuses a switch it does not list. That `disable-web-security` turns `webSecurity` off is UNVERIFIED here.

## Windows a page opened

`window_open` and `link_open` have the same fields, and `child` applies them in this order:

1. `base` is where the child starts.
   - `opener` (v9.4.4): the opener's own explicit preferences. If the opener is not a window but a guest or a view, its *effective* ones.
   - `features` (the others): nothing.
2. `features` is the sorted set of names that the page's feature string may set. **Any other name in the string has no effect (N4).** v9.4.4 has six, and the others the same without `enableRemoteModule`. For a link the set is empty.
3. `inherit` is a sorted list of `{"name", "value"}`. Where the opener's effective value is `value`, the child has it too, whatever the page asked for. `value` is always the stricter one, and `contextIsolation`, `nodeIntegration` and `sandbox` are always there. v44.12.2 lists `nodeIntegrationInWorker`, and the others do not.
4. `handlers` lists the app's hooks, `{"name", "preferences"}`, in the order Electron runs them (N5). Each may cancel the window. Where `preferences` is true, what the hook gives goes over all of the above. v12.0.0 to v21.x have two, `setWindowOpenHandler` and then `new-window`. At v19.1.9 a `new-window` listener cannot change a script-opened child's preferences, because its contents already exist. A window that a listener supplies itself is a creation of its own.
5. `session` comes last.
   - `opener`: the child is in the opener's browser context, whatever a hook says about `partition` or `session` (N15).
   - `own`: the child has the session its preferences name. A `session` object that came from the opener is unresolved: v9.4.4 copies it field by field, and what that gives is UNVERIFIED.

**Links.** At v9.4.4, v19.1.9 and v28.3.3, a link opened with no script makes a new `BrowserWindow`, so a hook's `partition` counts there. At v28.3.3 it also inherits nothing from its opener, so its `inherit` is empty. v44.12.2 treats a link as script. The validator holds rows to that (R6): `inherit` may be empty only from 22.0.0, whose `openGuestWindow` no longer calls `makeWebPreferences`, and a link with the opener's `session` has `window_open`'s `base`, `handlers` and `inherit`.

The child then goes through "Effective values" like any creation, with the kind `window-open`.

## Guests (N2)

`webview` says what a `<webview>`'s guest gets. `guest` applies it in this order:

1. `attributes` maps each attribute to a preference, `{"name", "preference", "value"}`, sorted by `name`. It has every attribute that sets a preference in that version, apart from `webpreferences`, and the validator requires them all (R6). A receipt uses it as its list (`grammar.md`, "Where a value came from"). `value` is how to read it:

   | `value` | The preference is |
   |---|---|
   | `flag` | true if the attribute is there, whatever its text, or else false |
   | `inverted-flag` | false if it is there, or else true |
   | `file-url` | the path of the `file:` URL it names on the embedder's page (R1) |
   | `text` | its text, and not set where that is empty or missing |
   | `unless-false` | false if its text is `false`, or else true |

   So v9.4.4's `enableremotemodule` turns `remote` **on** for a bare `<webview>`, unless the embedder has it off.
   **`file-url`** is `preload`'s, in every version (`web-view-attributes.ts`, `PreloadAttribute`). `file_url` is the reference:
   - The text is resolved as a URL against the page's own (`location.href`), as the URL Standard says. An empty one is not set.
   - If the result is not a `file:` URL, there is no preload. So a relative one on an `app://` page is none.
   - Otherwise the preload is the URL's path, decoded, without its query. So `./x.js` on `file:///app/index.html` is `/app/x.js`.
   - It is unresolved if the page's URL matters and is not known, or if the URL has a host, a drive letter, or an encoded separator. What Chromium's conversion does with those is UNVERIFIED.

   The documentation calls two attributes `enableblinkfeatures` and `disableblinkfeatures`. Electron reads the first as `blinkfeatures`, so the documented name does nothing.
2. The attribute `webpreferences` sets any preference, over the others. Its text is parsed as that version parses a feature string. If it names `preload` and there is a `preload` attribute too, the guest's preload is unresolved.
3. `inherit` works as it does for windows, from the embedder's effective values. Its list has no `webviewTag`, so a guest does not get that from its embedder.
4. `handlers` is always `will-attach-webview`. What it assigns goes over all of the above (`grammar.md`, "The hook rule").
5. `partition` says what decides the guest's partition, and so whether a hook can settle it.
   - `attribute`: the attribute alone. The guest is created before the hook runs, so the hook cannot (v9.4.4, v19.1.9).
   - `preferences`: what the steps above leave, so the hook can (v28.3.3, v44.12.2).
   - The change came in 20.0.0: `createGuest` makes the guest first at v19.1.0, and emits the event first at v20.0.0. The validator holds each row to that.
   - 20.0.0-beta.12 and beta.13 already emit the event first, and have no row ("A version's row").

   A guest with none has the default session, not its embedder's.

Three things a guest has are left out, because no class can depend on them:

- `zoomFactor` is the embedder's zoom at that moment;
- `offscreen` is true when the embedder's is;
- `allowpopups` sets `disablePopups`, which Electron does not document. Without that attribute the guest's `window.open` opens nothing, and the runtime must do the same.

## Sources

`sources` maps a document's name to its `url` and `sha256`. Every `source`, and every item of `sources`, is `{"document", "text"}`, where `text` is quoted from that document exactly. A document nothing cites is refused. `sh tests/electron/content-regenerate.sh` fetches each one, checks its digest, finds each quote, and compares each preference's `types` with the documented ones. It needs the network, so no suite runs it.

A quoted sentence of documentation says what Electron documents. Rows for `sandbox`, `nodeIntegrationInSubFrames` and every condition quote the source instead.

## Changes

`format` is 1. **A change to this format, or to what a field means, needs a new `format` and a new `I`.** A corrected value, a new row and a new source need neither, only a new `C`. An app that was converted before is still accepted, as long as an enforced class takes what the table now decides. That does not cover a corrected rule that overrides what the app itself set (`grammar.md`, "The recorded set", rule 4).

## Left to Drydock

The real table's versions. `inventory.json`'s `releases` are the ones Recaulk pins.
