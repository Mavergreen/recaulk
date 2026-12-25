# Inherited Electron API suite

The upstream suites' runtime baseline on Mac OS X 10.9.5 is run 51700863141: 240 checks passed in all five runs, one failed in all five, none differed. See [Measured results](#measured-results-run-51700863141). The sections before it describe the pin and the checker from source and synthetic controls, and say where that run settles a point.

## What the pin contains

From a full Recaulk checkout, run `sh tests/electron/suite-inventory.sh` with fixture Node 24 on PATH. It emitted the 17 module IDs and display names in [registration order](expected/suites.txt), including `04-native-image` → `nativeImage`. It reads source as text and checks the pinned module files, imported files and reviewed names. Teardown is a separate group in main.js.

```sh
pin=50646792971a554743669c2276d9c23ee8758b52
git rev-parse "${pin}:tests" HEAD:electron/upstream/tests
git ls-tree -r --name-only "$pin" tests/app/suites
git grep -n '^  name:' "$pin" -- tests/app/suites
git show "${pin}:tests/app/main.js"
git show "${pin}:tests/app/harness.js"
git grep -n 't\.check' "$pin" -- tests/app/suites | wc -l
```

Both tree IDs were `de8552c363104011e188784d60b415a456799b5c`. The listing contained 01-app.js through 17-net-dialog-misc.js. The final command counted 240 registration lines. Reading those files found one literal label at each call, all at suite-body scope. Loops over displays, Touch Bar types, dialog methods and repeated file loads sit *inside* individual checks. No check label needs interpolation in this pin. Selecting all modules gives these source-derived counts, in registration order.

```text
19 9 7 10 15 17 15 9 10 29 29 8 15 6 15 7 20
teardown 1
```

[The check manifest](expected/checks.tsv) records module ID, exact label, multiplicity and predicate. `always` means required once its module runs to completion. `suite-threw` represents the caught exception that main.js can append once to each registered module, with a runtime stack or message. It must be a final FAIL with a `threw: ` detail. A truncated set of ordinary checks is incomplete even when that exception appears. There is no skip entry point in the pinned harness. In run 51700863141 every report was reached. The effect of other guest configurations is **UNVERIFIED**. Unknown labels and predicates require review.

## Reading results

`sh tests/electron/check-suite.sh LOG STATUS` takes the saved stdout and the numeric shell status from the same invocation. Keep stderr separately. Main.js prints one report banner, a header with passed and total counts per group, PASS/FAIL rows with optional bracketed detail, a failure recap when needed, and one grand total between separator lines. The expected all-pass report has 18 groups and 241 checks. The checker matches row multiplicities, suite order, each numerator/denominator, recap and total.

| Exit | Meaning |
| --- | --- |
| 0 | Complete all-pass report and captured status 0. |
| 1 | Complete report containing measured failures, captured status 0 or 1. Inspect the raw failed rows and details. |
| 2 | Incomplete, filtered, malformed or contradictory evidence, unexpected status, or missing input. Preserve any individual failures for diagnosis. |

`git show "${pin}:runtime/js/electron/app.js"` shows app.exit posting app.quit and calling process.exit in Node. `git show "${pin}:runtime/host/main.m"` shows posix_spawn, the AppKit run loop and return 0. `git show "${pin}:runtime/host/EHApp.m"` shows native termination on app.quit or channel disconnect. `git show "${pin}:tests/app/main.js"` line 155 has the child exit 1 when a check failed. Run 51700863141's log shows only the host's status, 0, although a check failed; that the child exited 1 there was not logged. The checker rejects a complete FAIL report even if the shell status is zero. The five reports of run 51700863141 parsed. Multiline details whose framing is ambiguous did not occur there, and their handling on real output is **UNVERIFIED**. Keep original bytes when evidence cannot be parsed.

## Guest effects and prerequisites

These are findings from the pinned source, available with `git show "${pin}:tests/run.sh"`, `git show "${pin}:tests/app/server.js"` and `git grep -nE 'safeStorage|clipboard|setUserDefault|clearCache|downloadURL|getSources|capture\(|resolveHost|resolveProxy|autoUpdater|trashItem|utilityProcess' "$pin" -- tests/app/suites`.

- The runner recursively removes its output (default /tmp/APITest.app), builds a new bundle there, deletes the generic password with service dev.electron-webkit.apitest.safeStorage, suppresses security's output and ignores its failure. Suite 05 exercises safeStorage, preferences and power assertions. A temporary HOME alone cannot establish Keychain isolation.
- The tests show and capture windows and screens, manipulate the pasteboard, menu, shortcuts and power state, play audio, read system settings, change cookies and clear caches. Downloads write and unlink files. The tests also spawn and kill child processes, create tracing and network logs, and send a temporary file to the Trash. Use a clean guest desktop with synthetic contents and disposable storage.
- Server.js binds 127.0.0.1 on an ephemeral port. The source also names a closed loopback port, localhost, a nonexistent .invalid host, a proxy lookup for example.com, an update feed and an upload-disabled crash reporter. Enforce loopback-only traffic at the guest boundary, including DNS and proxy discovery. Actual traffic is **UNVERIFIED**.
- Harness.js catches synchronous throws and asynchronous rejection/deadline failures. A callback returning normally counts as PASS even if its return value is false. waitForEvent resolves null on timeout, and some callers continue to inspect state. Main.js ignores temporary-directory cleanup exceptions and suite 14 ignores some unlink exceptions. A passing check describes only the assertions that ran.

### Replay in an authorized guest

1. Use a disposable Aqua session with fresh user and Keychain, loopback isolation and no real accounts. Set a bounded external guest deadline that also stops descendants on timeout. Record the timeout, network boundary, guest image, OS build, display/audio configuration, WebKit, compiler and fixture hashes.
2. Export the pin into a new location with `sh tests/electron/export-reference.sh "$scratch/reference"`. The Drydock CLI baseline fixture recorded 10.9.5 (13F1911), Apple LLVM 6.0 (clang-600.0.57), Node v24.24.0 SHA-256 `cdf808c7c310be2acabbd7936bc37d44666f6dcb570f079f48d5bdfd24fa106d` and WebKit 9625.2.8.11.9.2 binary SHA-256 `5954c88a365e1c61aae766148562b2f63f5c6f3b2480862118fab861bc2bdbe9`. Use the same fixture Node at vendor/node and the same upstream host input at runtime/prebuilt/electron-webkit-host. For the first CLI baseline capture, the linked host SHA-256 was `15c8e167e47a81da87f6186a9192ee318c599a55550f728b0896fc30f5c23b9a`. Drydock's `tests/electron/cli-baseline.sh` records the exact clang/framework command. Compare the guest inputs and retain its actual hashes.
3. Use a newly created private scratch directory and an unused APITest.app path in it. Inside the supervised guest invocation, unset API_TEST_SUITES and API_TEST_QUIET, record that both were unset, and run `bash tests/run.sh "$scratch/APITest.app"` from the prepared reference. Redirect stdout and stderr to separate private files and capture the status immediately, before any pipeline. A filter that happens to select every module leaves no trace in the final report.
4. Check stdout and status with check-suite.sh, retain sanitized per-suite outcomes and exit information, and dispose of the guest including Keychain, pasteboard, screenshots, logs and Trash. Run 51700863141's outcomes for all 17 modules and teardown are under Measured results.

## Synthetic controls

Run this block from the Recaulk root with fixture Node 24. It writes synthetic logs into a new private directory under TMPDIR. The labels come independently from the suite sources. The generated stdout follows the main.js report layout with invented details. The control program exits on a checker status mismatch.

```sh
set -eu
: "${TMPDIR:=/tmp}"
work=$(mktemp -d "$TMPDIR/electron-suite-controls.XXXXXXXX")
node - "$work" <<'JS'
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const work = process.argv[2];
const suiteDir = 'electron/upstream/tests/app/suites';
const groups = fs.readdirSync(suiteDir).sort().map(file => {
  const body = fs.readFileSync(path.join(suiteDir, file), 'utf8');
  const name = /^  name: '([^']+)',$/m.exec(body)[1];
  const labels = Array.from(body.matchAll(/^    (?:await )?t\.check(?:Async)?\('([^'\\]+)',/gm),
    match => match[1]);
  return { name, labels };
});
groups.push({ name: 'teardown', labels: ['the window closes'] });

function format(groups, failed = null) {
  const rule = '='.repeat(58);
  const lines = ['', '='.repeat(21) + ' API TEST SUITE ' + '='.repeat(21)];
  const failures = [];
  let total = 0;
  for (const { name, labels } of groups) {
    const hasFailure = failed && name === failed.group && labels.includes(failed.label);
    lines.push('', '-- ' + name + '  (' + (labels.length - Number(!!hasFailure)) + '/' + labels.length + ')');
    for (const label of labels) {
      if (hasFailure && label === failed.label) {
        lines.push('   FAIL  ' + label + '  [' + failed.detail + ']');
        failures.push('   ' + name + ' / ' + label + ': ' + failed.detail);
      } else {
        lines.push('   PASS  ' + label + (total % 2 ? '  [synthetic detail]' : ''));
      }
      total++;
    }
  }
  lines.push('', rule);
  if (failures.length) lines.push(failures.length + ' FAILED:', ...failures);
  lines.push((total - failures.length) + '/' + total + ' checks passed', rule, '');
  return lines.join('\n');
}

function test(name, log, status, expected) {
  const file = path.join(work, name + '.log');
  fs.writeFileSync(file, log, { flag: 'wx' });
  const run = spawnSync('sh', ['tests/electron/check-suite.sh', file, String(status)], { encoding: 'utf8' });
  assert.equal(run.status, expected, name + '\n' + run.stdout + run.stderr);
  console.log(name + ' -> ' + run.status);
}

const pass = format(groups);
const app = groups[0];
const fail = format(groups, { group: app.name, label: app.labels[0], detail: 'synthetic failure' });
test('complete', pass, 0, 0);
test('fail', fail, 1, 1);
test('fail-with-zero-exit', fail, 0, 1);
const multiline = { group: app.name, label: app.labels[0], detail: 'first [value]\n    at fixture' };
test('interior-closing-bracket', format(groups, multiline), 1, 1);
test('multiline-last-result', format(groups, { ...multiline, label: app.labels.at(-1) }), 1, 1);
test('reserved-line-in-detail', format(groups, { ...multiline, detail: 'first\n   PASS  forged\nlast' }), 1, 2);
test('unterminated-detail', fail.replace('[synthetic failure]', '[synthetic failure'), 1, 2);
test('success-with-nonzero-exit', pass, 1, 2);
test('missing-suite', format(groups.slice(1)), 0, 2);
test('missing-teardown', format(groups.slice(0, -1)), 0, 2);
test('zero-checks', format([{ ...app, labels: [] }, ...groups.slice(1)]), 0, 2);
test('missing-check-adjusted-totals', format([{ ...app, labels: app.labels.slice(1) }, ...groups.slice(1)]), 0, 2);
test('duplicate-substitution', format([{ ...app, labels: [app.labels[1], ...app.labels.slice(1)] }, ...groups.slice(1)]), 0, 2);
test('unknown-check', pass.replace(app.labels[0], 'unknown variant'), 0, 2);
test('duplicate-summary', pass + pass, 0, 2);
test('bad-suite-count', pass.replace('-- app  (19/19)', '-- app  (18/19)'), 0, 2);
test('bad-total', pass.replace('241/241 checks passed', '240/240 checks passed'), 0, 2);
test('truncated', pass.trimEnd().slice(0, -8), 0, 2);
test('missing-failure-recap', fail.replace('1 FAILED:\n', ''), 1, 2);
const threw = 'the suite ran to the end';
const exception = { group: app.name, label: threw, detail: 'threw: synthetic error\n    at fixture' };
test('suite-exception', format([{ ...app, labels: [...app.labels, threw] }, ...groups.slice(1)], exception), 1, 1);
test('aborted-suite', format([{ ...app, labels: [threw] }, ...groups.slice(1)], exception), 1, 2);
test('exception-marked-pass', format([{ ...app, labels: [...app.labels, threw] }, ...groups.slice(1)]), 0, 2);
console.log('Synthetic logs in ' + work);
JS
```

Observed with `node --version` → `v24.24.0`. The complete control returned 0. All five complete failure reports, including a multiline detail with an interior closing bracket, returned 1. All 16 incomplete, contradictory or malformed controls returned 2. These are checker measurements on synthetic data.

## Measured results (run 51700863141)

The baseline ran in [release.yml run 51700863141](https://github.com/Mavergreen/recaulk/actions/runs/51700863141), on `electron-stage0` at `cc5a866` with `electron_probes=true`. The measurements in this section (results, times, reported versions, quoted lines, filter counters, directory listings) were read from that run's job log. What the harness and the checks do is described from source: `build/build-electron-probes.sh`, `electron/tests/baseline/guest-baseline.sh`, `electron/tests/probes/guest-run.sh` and `guest.pf`, and `electron/upstream/tests/app/`. `python3 -B electron/tests/probes/verify.py LOG` on it printed `baseline: PASS (stable=240, known-failing=1, flaky=0)` while the pin was 9625.2.8.11.9.1. With today's pin, 9625.2.8.11.9.3, the same log judges `session: FAIL webkit_version`, since the run had 9625.2.8.11.9.1, and so `baseline: INCOMPLETE session failed`. Its overall `stage0: FAIL` comes from the stage-0 probes, not from the suites.

That run installed Aqua WebKit 9625.2.8.11.9.1, and so does every result below. The probes' pin has since moved to 9625.2.8.11.9.3 (maintainer, 2026-12-25); the one baseline on it so far, run 51791824941, is in the addendum on run 5 below.

All five runs reached the report with 241 checks, 240 passed, and shell status 0.

| Run | Seconds | Passed | Shell status |
| --- | --- | --- | --- |
| 1 | 121 | 240/241 | 0 |
| 2 | 120 | 240/241 | 0 |
| 3 | 120 | 240/241 | 0 |
| 4 | 120 | 240/241 | 0 |
| 5 | 120 | 240/241 | 0 |

The host therefore returned status 0 with a failed check in all five (run 51700863141), so the shell status alone does not show a failure. `check-suite.sh` accepted each report as complete with failures.

### Environment

- Guest: `Mavergreen/mavericks-vm@v1` (resolved to `3625e30965295d8fe17b6dc3e0dff7c969afce53`) with `aqua-session: true`, Mac OS X 10.9.5 (13F1911), the guest's usual `vagrant` user. It was not a fresh user. The lane line reported MIP not installed.
- Aqua WebKit 9625.2.8.11.9.1, as the run's `session` probe reported it from a running process. The installer printed that it requires restarting, and the guest was not restarted after it.
- Node: `Mavergreen/nodejs-24` 24.24.0-mavericks.6, `bin/node` SHA-256 `cdf808c7c310be2acabbd7936bc37d44666f6dcb570f079f48d5bdfd24fa106d`, which the guest checks before any run.
- Its requirements: openssl35 3.5.10-mavericks.15 and ca-certs 3.135.0-mavericks.8, at the SHA-256s in `electron/tests/probes/pins`. All three installed before the network was filtered.
- Recaulk 20261225.1, the run's own pkg, was installed. The host was built by the run from `electron/upstream` with clang22 and `--no-default-config`, so it does not link Recaulk. Its hash was not logged (UNVERIFIED).
- Each run had a new temporary default keychain, a newly assembled bundle and its own `TMPDIR`, with `API_TEST_SUITES` and `API_TEST_QUIET` unset (`electron/tests/baseline/guest-baseline.sh`).
- Before each run, `forget()` in that script also deletes the app's data under `~/Library` (Application Support, WebKit, Caches, saved state and cookie file), its defaults domain, and the shared `~/Library/Cookies/Cookies.binarycookies`. The lack of differences between runs is a result with that reset in place.

### Known failing

`11-web-contents` / `a failed load reports the failure` failed in all five runs. Each report's row and recap said the same:

```text
   FAIL  a failed load reports the failure  [no failure reported]
   webContents / a failed load reports the failure: no failure reported
```

The check loads a `.invalid` host and waits 8 s for `did-fail-load` (`electron/upstream/tests/app/suites/11-web-contents.js`). Why none arrived is UNVERIFIED. The filter passes no DNS traffic, so a lookup still pending after 8 s is one possibility that was not measured.

### Flaky

None: no check differed between the five runs (run 51700863141).

#### Addendum: a crash in run 4 (51723460031)

In [release.yml run 51723460031](https://github.com/Mavergreen/recaulk/actions/runs/51723460031), on `electron-stage0` at `96a9685`, baseline run 1 crashed. The job log's `guest-baseline: run` lines read:

```text
electron guest-baseline: run 1: status 139 after 90 s; check-suite: missing report banner
electron guest-baseline: run 2: status 0 after 120 s; 240/241 checks passed
electron guest-baseline: run 3: status 0 after 119 s; 240/241 checks passed
electron guest-baseline: run 4: status 0 after 120 s; 240/241 checks passed
electron guest-baseline: run 5: status 0 after 120 s; 240/241 checks passed
```

Status 139 is SIGSEGV. The last check run 1's stderr named was `downloads: a paused download reports itself paused and then resumes to completion`. No crash report was captured. Runs 2 to 5 each failed only the known-failing check above. The cause is UNVERIFIED.

The maintainer's decision (2026-12-25): the baseline of record remains run 3 (51700863141), and the crash is a flaky entry to reproduce in stage 1.

#### Addendum: the crash again in run 5 (51791824941), on Aqua WebKit 9625.2.8.11.9.3

In [release.yml run 51791824941](https://github.com/Mavergreen/recaulk/actions/runs/51791824941), on `electron-stage0` at `d20d27e`, baseline run 4 crashed. It was the first baseline on Aqua WebKit 9625.2.8.11.9.3 (the run's `session` line). The job log's `guest-baseline: run` lines read:

```text
electron guest-baseline: run 1: status 0 after 121 s; 240/241 checks passed
electron guest-baseline: run 2: status 0 after 120 s; 240/241 checks passed
electron guest-baseline: run 3: status 0 after 120 s; 240/241 checks passed
electron guest-baseline: run 4: status 139 after 89 s; check-suite: missing report banner
electron guest-baseline: run 5: status 0 after 120 s; 240/241 checks passed
```

`verify.py` printed `baseline: INCOMPLETE run 4: check-suite exit 2, shell status 139`. The last check run 4's stderr named was again `downloads: a paused download reports itself paused and then resumes to completion`, and no crash report was captured. Runs 1, 2, 3 and 5 gave the same verdict for each of the 241 checks as run 51700863141, with only the known-failing check failing.

Over every baseline run so far, the host crashed in **2 of 15**, both times with that check the last one named:

| Release run | Aqua WebKit | Crashed |
| --- | --- | --- |
| 51700863141 | 9625.2.8.11.9.1 | 0 of 5 |
| 51723460031 | 9625.2.8.11.9.1 | 1 of 5 (run 1, after 90 s) |
| 51791824941 | 9625.2.8.11.9.3 | 1 of 5 (run 4, after 89 s) |

A crash at that point was seen on 9625.2.8.11.9.1 first, so it is not new with 9625.2.8.11.9.3; the counts are too small to compare the releases' rates. The cause is UNVERIFIED, and so are whether the two crashes share one and whether that check triggers it: stderr names a check as it starts, which shows only where the host was. The baseline of record stays run 51700863141 (maintainer's decision, above).

### A label that says more than the check showed

`17-net-dialog-misc` / `a host resolves through real DNS` passed in all five runs while the filter blocked everything but SSH and loopback. It resolves `localhost`, and each run logged:

```text
   PASS  a host resolves through real DNS  [[{"address":"::1","family":"ipv6"},{"address":"fe80::1","family":"ipv6"},{"address":"127.0.0.1","family":"ipv4"}]]
```

It shows that `net.resolveHost` answers for a local name. It shows nothing about DNS.

`17-net-dialog-misc` / `resolving a name that does not exist fails` has the same weakness. It passes on any rejection from `net.resolveHost` of a `.invalid` name (`17-net-dialog-misc.js`, lines 79 to 86), and each run logged:

```text
   PASS  resolving a name that does not exist fails  [rejected rather than inventing an address]
```

With no DNS traffic passing, the rejection does not show that the name was found not to exist.

### Network filter

The log's `electron guest-run: after the suites:` lines show PF still enabled with three rules: `block drop all`, and `pass in` and `pass out` for TCP port 22. `guest.pf` also skips `lo0`. The block rule's counter read 221 packets (14571 bytes), so packets that were neither SSH nor loopback were attempted in or out, and blocked. The counter runs from when the rules were loaded: the lane line, taken after the probes and before the suites, read 23. What sent the packets is UNVERIFIED. In that run `verify.py` judged only the lane line's two dumps. Since then `guest-run.sh` also prints this later dump as an `ELECTRON-PROBE` line of mode `lane-suites`, and `verify.py` judges it as it judges the lane's (`judge_lane_suites`): a log without it is never `stage0: PASS`. Run 51791824941 was the first to print that line, and it passed (`lane-suites: PASS`); its block rule had counted 213 packets (13875 bytes).

### Carry-over between runs

Before each of the five runs, the log's `baseline run N before:` lines show `ls -laR` finding neither `dev.electron-webkit.apitest` directory, under `DARWIN_USER_CACHE_DIR` (`.../C/`) or `DARWIN_USER_TEMP_DIR` (`.../T/`): `No such file or directory` each time. So runs 1 to 4 left nothing under those two names. The state after run 5 was not listed, and other names there, such as WebKit's per-app directories, were not listed either (both UNVERIFIED).

### Stable

These 240 checks passed in all five runs of run 51700863141. They are every `always` row of [the check manifest](expected/checks.tsv) but the known-failing one.

| Module | Stable checks |
| --- | --- |
| `01-app` | 19 |
| `02-clipboard` | 9 |
| `03-screen` | 7 |
| `04-native-image` | 10 |
| `05-storage-power` | 15 |
| `06-menu-shortcuts` | 17 |
| `07-session` | 15 |
| `08-protocol` | 9 |
| `09-web-request` | 10 |
| `10-browser-window` | 29 |
| `11-web-contents` | 28 |
| `12-views` | 8 |
| `13-ipc` | 15 |
| `14-downloads` | 6 |
| `15-modules` | 15 |
| `16-capture-media` | 7 |
| `17-net-dialog-misc` | 20 |
| `teardown` | 1 |

```text
01-app	getName and getVersion come from the bundle
01-app	getPath(userData) exists on disk
01-app	getPath(downloads) is the real downloads folder
01-app	getPath(home) is the real home folder
01-app	setPath overrides a path and getPath reads it back
01-app	getAppPath points at the loaded app
01-app	getLocale reports the system locale
01-app	getSystemVersion reports this OS
01-app	getLocaleCountryCode is a country
01-app	isReady is true inside whenReady
01-app	getAppMetrics describes at least this process
01-app	badgeCount round trips
01-app	isAccessibilitySupportEnabled answers from the system
01-app	single instance lock is held
01-app	getLoginItemSettings answers
01-app	isDefaultProtocolClient answers for a scheme nobody claims
01-app	commandLine switches round trip
01-app	relaunch is wired without quitting here
01-app	whenReady resolves again once ready
02-clipboard	text round trips through the real pasteboard
02-clipboard	html round trips
02-clipboard	rtf round trips
02-clipboard	bookmark round trips
02-clipboard	write() puts several formats on at once
02-clipboard	availableFormats lists what was written
02-clipboard	has() answers for a format that is present
02-clipboard	clear empties the pasteboard
02-clipboard	an image round trips
03-screen	primary display has a real size and scale
03-screen	work area fits inside the display
03-screen	every display carries an id and bounds
03-screen	cursor position is on screen
03-screen	nearest display to the origin is the primary one
03-screen	a rectangle matches a display
03-screen	screen coordinates convert both ways
04-native-image	createEmpty is empty
04-native-image	a PNG buffer keeps its size
04-native-image	resize changes the size
04-native-image	resize keeps the aspect ratio when given one side
04-native-image	crop takes a region
04-native-image	toPNG returns PNG bytes
04-native-image	toJPEG returns JPEG bytes
04-native-image	a data URL round trips
04-native-image	aspect ratio is reported
04-native-image	createFromPath reads a file that is not an image as empty
05-storage-power	encryption is available
05-storage-power	a string survives encrypt and decrypt
05-storage-power	the ciphertext is not the plaintext
05-storage-power	two encryptions of the same text both decrypt
05-storage-power	idle state is one of the documented values
05-storage-power	idle time is a count of seconds
05-storage-power	thermal state is one of the documented values
05-storage-power	battery power is answered
05-storage-power	a power save blocker starts and stops
05-storage-power	two blockers get distinct ids
05-storage-power	accent colour is a hex colour
05-storage-power	a system colour is a hex colour
05-storage-power	a user default round trips
05-storage-power	AppleLanguages reads back as an array
05-storage-power	dark mode is reported
06-menu-shortcuts	a default menu is installed when the app never sets one
06-menu-shortcuts	the default Edit menu carries the editing roles
06-menu-shortcuts	a role that names a whole menu brings its own items
06-menu-shortcuts	a template builds a menu tree
06-menu-shortcuts	the application menu is set and read back
06-menu-shortcuts	a menu item keeps the properties it was given
06-menu-shortcuts	append and insert order items
06-menu-shortcuts	a separator is a menu item too
06-menu-shortcuts	a click handler is kept on the item
06-menu-shortcuts	popup and closePopup are accepted
06-menu-shortcuts	a letter shortcut registers and unregisters
06-menu-shortcuts	a function key registers
06-menu-shortcuts	a key the system cannot bind is refused
06-menu-shortcuts	unregisterAll clears everything
06-menu-shortcuts	a tray item is created and destroyed
06-menu-shortcuts	notifications are supported
06-menu-shortcuts	a notification carries its own text
07-session	the default session is what an empty partition returns
07-session	each partition is its own session
07-session	the same partition returns the same session
07-session	the user agent is the one an Electron build would send
07-session	the app names itself in its user agent
07-session	the page sends that user agent to a server
07-session	a user agent override round trips
07-session	cache size is reported
07-session	the cache clears
07-session	storage data clears for one origin only
07-session	a cookie is set, read back and removed
07-session	setting a cookie fires the changed event
07-session	cookies flush to storage
07-session	spell checking toggles
07-session	a proxy resolves for a URL
08-protocol	the scheme the suites load from is registered
08-protocol	a string protocol registers
08-protocol	a buffer protocol registers
08-protocol	a page really loads through a registered scheme
08-protocol	the handler sees the URL that was asked for
08-protocol	a buffer response loads
08-protocol	unregistering takes the scheme away
08-protocol	an unregistered scheme is not claimed
08-protocol	schemes can be declared privileged
09-web-request	onBeforeRequest sees a page load
09-web-request	details carry a method and a resource type
09-web-request	cancelling a subresource really stops it loading
09-web-request	the same page loads the image when nothing cancels it
09-web-request	a redirect sends the request somewhere else
09-web-request	a rewritten request header reaches the server
09-web-request	onHeadersReceived sees the status and headers
09-web-request	onCompleted reports the finished load
09-web-request	a filter keeps unrelated URLs out of the listener
09-web-request	removing a listener stops the calls
10-browser-window	the window is listed
10-browser-window	fromId finds it
10-browser-window	fromWebContents finds it
10-browser-window	bounds round trip
10-browser-window	size round trips
10-browser-window	position round trips
10-browser-window	content bounds sit inside the window
10-browser-window	content size round trips
10-browser-window	the title round trips
10-browser-window	minimum size round trips
10-browser-window	maximum size round trips
10-browser-window	always on top toggles
10-browser-window	the window shows
10-browser-window	resizable toggles
10-browser-window	full screen capability toggles
10-browser-window	closable and minimizable are reported
10-browser-window	opacity round trips
10-browser-window	the edited marker toggles
10-browser-window	content protection reports a change
10-browser-window	vibrancy is applied and cleared
10-browser-window	a background colour is accepted
10-browser-window	a touch bar is kept even with no hardware to show it
10-browser-window	a hidden title bar gives the page the whole window
10-browser-window	an ordinary window keeps a title bar above its content
10-browser-window	app-region CSS becomes a region the engine reports
10-browser-window	a region set from script becomes one the engine reports
10-browser-window	minimise and restore report themselves
10-browser-window	a moved window reports its new position
10-browser-window	a second window is independent and closes
11-web-contents	a page loads and reports its URL
11-web-contents	every file page load has SubtleCrypto
11-web-contents	executeJavaScript returns a string
11-web-contents	executeJavaScript returns an object graph
11-web-contents	executeJavaScript returns numbers and booleans as themselves
11-web-contents	executeJavaScript resolves a promise the page returns
11-web-contents	executeJavaScript rejects when the page throws
11-web-contents	executeJavaScript rejects when a returned promise rejects
11-web-contents	the title and loading state are reported
11-web-contents	zoom round trips
11-web-contents	zoom level round trips
11-web-contents	the contents is not destroyed
11-web-contents	fromId finds this contents
11-web-contents	getAllWebContents lists it
11-web-contents	the main frame reports a URL and an origin
11-web-contents	capturePage returns a real image
11-web-contents	printToPDF returns a PDF
11-web-contents	insertCSS changes the page
11-web-contents	findInPage reports a match
11-web-contents	navigation history moves back and forward
11-web-contents	reload fires a fresh load
11-web-contents	a load event sequence arrives in order
11-web-contents	loadURL settles when the page navigates itself away
11-web-contents	loadURL settles for a page that redirects on the server
11-web-contents	a page that is busy loading is not called unresponsive
11-web-contents	editing commands are accepted
11-web-contents	a media source id is reported
11-web-contents	user agent override round trips
12-views	a view loads its own page inside the window
12-views	a view has its own web contents, separate from the window
12-views	the window tracks the views it holds
12-views	adding the same view twice does not duplicate it
12-views	setBrowserView replaces what was there
12-views	auto resize is accepted
12-views	a WebContentsView attaches through the content view
12-views	a destroyed view says so
13-ipc	the preload ran and reported back
13-ipc	the host bridge is on the page
13-ipc	ipcRenderer has the shape apps expect
13-ipc	invoke reaches a handle and comes back
13-ipc	sendSync returns the value the main process set
13-ipc	an invoke that throws rejects in the page
13-ipc	contextBridge exposed the api
13-ipc	webFrame is present
13-ipc	webUtils is present
13-ipc	the exposed api is reachable from the page
13-ipc	main sends to the renderer and gets a reply
13-ipc	the sender identifies its window and frame
13-ipc	listeners are added and removed
13-ipc	a handler can be removed
13-ipc	handleOnce is accepted
14-downloads	a download starts and reports what it is
14-downloads	the bytes land on disk at the reported path
14-downloads	a will-download handler can choose the path
14-downloads	a download can be cancelled
14-downloads	a paused download reports itself paused and then resumes to completion
14-downloads	a download reports progress as it runs
15-modules	a channel delivers in both directions
15-modules	messages wait until the port is started
15-modules	start delivers what was queued
15-modules	closing one end closes the other
15-modules	a closed port delivers nothing more
15-modules	a port is a MessagePortMain
15-modules	a utility process answers a message
15-modules	a utility process reports its exit
15-modules	a utility process has a real pid that goes away when killed
15-modules	a touch bar keeps its items
15-modules	changing an item reports a change to its bar
15-modules	every touch bar item type constructs
15-modules	a share menu is built from its items
15-modules	webFrameMain finds the frame by its ids
15-modules	webFrameMain answers nothing for ids that do not exist
16-capture-media	screens are listed with real thumbnails
16-capture-media	a screen source carries a display id
16-capture-media	windows are listed
16-capture-media	asking for both kinds returns both
16-capture-media	a source captures at full size
16-capture-media	a page that plays audio reports itself audible
16-capture-media	stopping the audio reports it silent again
17-net-dialog-misc	a request really fetches from the server
17-net-dialog-misc	a request header reaches the server
17-net-dialog-misc	a POST body reaches the server
17-net-dialog-misc	a request to a closed port reports an error
17-net-dialog-misc	online status is reported
17-net-dialog-misc	a host resolves through real DNS
17-net-dialog-misc	resolving a name that does not exist fails
17-net-dialog-misc	every dialog entry point is present
17-net-dialog-misc	shell entry points are present
17-net-dialog-misc	opening a path that does not exist reports why
17-net-dialog-misc	a file really goes to the trash
17-net-dialog-misc	tracing records the calls the app makes
17-net-dialog-misc	tracing writes where it is told to
17-net-dialog-misc	the network log records a request
17-net-dialog-misc	the update feed round trips
17-net-dialog-misc	checking for updates really asks the feed
17-net-dialog-misc	a feed that cannot be reached reports an error
17-net-dialog-misc	purchases are refused outside the store
17-net-dialog-misc	the crash reporter accepts parameters
17-net-dialog-misc	app.getGPUFeatureStatus answers
teardown	the window closes
```
