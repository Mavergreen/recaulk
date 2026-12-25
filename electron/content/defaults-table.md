# The defaults table, format 1

The defaults table says what a page's preferences are when the app did not set them, for each original Electron version (interfaces seam 5). Drydock owns the real table and publishes it as an artifact. Recaulk's content names it and pins it by digest (`content.json`'s `defaults_table`). Recaulk defines the format, here, because its runtime must compute a configuration's effective values from the table alone.

`I1-C0/defaults-table.json` is a **stand-in** (`"stand_in": true`), built from `src/defaults-table.json`. It has three versions: 9.4.4, for amendment 3's fixtures; 28.3.3, the version upstream's host presents as its own; and 44.12.2, Paseo's. Each row covers that one release and claims nothing about its neighbours.

`defaultslib.py` is the reference: `validate` checks a table, `effective` and `window_open` compute from it, and `classify` matches the result. `electron/tests/content/test_defaults.py` tests them.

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
| `electron` | the ranges the row covers |
| `preferences` | every `webPreferences` name of those versions, sorted by `name` |
| `after_defaults` | what Electron changes once the defaults are filled in |
| `app` | what an app-wide call changes |
| `remote` | `preference`: the one that turns the built-in `remote` module on, or null where there is none; and `source` |
| `window_open` | what a child window gets |

**A preference** is `{"default", "name", "source", "when"}`.

- `default` is a boolean, an integer, a string, or null for "no value".
- `when` is a list of conditional defaults, `{"default", "if", "source"}`, tried in order. The first that holds replaces `default`.
- An `if` is a list of `{"in", "name"}`, and holds when each named preference's value is one of its `in`. So "or" is two items of `when`. A condition reads the value after its own default, and conditions may not form a cycle.
- The names must be exactly those `preferences.json` has for the row's versions, and none may come or go inside a range.

`after_defaults` items are `{"if", "set", "source"}`, and apply in order, over explicit values too. `app` items have a record's name as `if`; format 1 has one, `enable_sandbox`.

## Effective values

In this order:

1. Take each preference the app set explicitly. A name the row lacks refuses.
2. Fill in each other one from its first `when` that holds, or else its `default`.
3. Apply `after_defaults`.
4. Apply `app` for each app-wide record that is set.
5. Derive `remote` and the partition's kind, as `grammar.md` says.

If a condition depends on an unresolved value, so does what it decides.

What the source says, for the stand-in's versions:

- **`sandbox`** defaults to false at v9.4.4. At v28.3.3 and v44.12.2 it defaults to true, unless `nodeIntegration` *or* `nodeIntegrationInWorker` is true (`web_contents_preferences.cc`). Electron's documentation names only the first.
- **`allowRunningInsecureContent`** defaults to true when `webSecurity` is false, in all three.
- **`nativeWindowOpen`** is forced on by `sandbox` at v9.4.4, whatever the app set.
- **`app.enableSandbox()`** turns `sandbox` on in all three, over an explicit false.

A command-line switch can change these too. No row says how, because every class refuses a switch it does not list. That `disable-web-security` turns `webSecurity` off is UNVERIFIED here.

## Child windows

`window_open` is what a `window.open` child gets before its own defaults are filled in:

- `base` is where it starts: `opener`, the opener's own explicit preferences with the page's feature string over them (v9.4.4), or `features`, the feature string alone (v28.3.3, v44.12.2). A child of the second kind has no preload unless the app's handler gives it one.
- `inherit` is a sorted list of `{"name", "value"}`. Where the opener's effective value is `value`, the child has it too, whatever the page asked for. v44.12.2 lists `nodeIntegrationInWorker`, and v28.3.3 does not.
- `session` is `opener`: the child is in the opener's browser context.
- `handler` names the app's hook whose preferences go over all of that: `new-window`, or `setWindowOpenHandler`.

The child then goes through "Effective values" like any creation.

## Sources

`sources` maps a document's name to its `url` and `sha256`. Every row's `source` is `{"document", "text"}`, where `text` is quoted from that document exactly. A document nothing cites is refused. `sh tests/electron/content-regenerate.sh` fetches each one, checks its digest and finds each quote. It needs the network, so no suite runs it.

A quoted sentence of documentation says what Electron documents. Rows for `sandbox`, `nodeIntegrationInSubFrames` and every condition quote the source instead.

## Left to Drydock

- The real table's versions. `inventory.json`'s `releases` are the ones Recaulk pins.
- A name an app still sets after Electron stopped reading it, such as `nativeWindowOpen` from 18.0.0. Today it is unknown to those versions, so it is `unresolved`. If that refuses real apps, the format needs a way to say "ignored".
