# Inherited Electron API suite

**Runtime baseline blocked.** No authorized disposable Mac OS X 10.9.5 GUI guest with a fresh user, fresh Keychain, installed test WebKit and Node, and loopback-only networking was available. The runner, GUI and suites were never launched for this baseline. Every suite outcome, the shell exit status, emitted names, counts and timing on that configuration remain **UNVERIFIED**.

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

[The check manifest](expected/checks.tsv) records module ID, exact label, multiplicity and predicate. `always` means required once its module runs to completion. `suite-threw` represents the caught exception that main.js can append once to each registered module, with a runtime stack or message. It must be a final FAIL with a `threw: ` detail. A truncated set of ordinary checks is incomplete even when that exception appears. There is no skip entry point in the pinned harness. Which callbacks throw, which time out, whether a report is reached, and the effect of guest configuration are **UNVERIFIED**. Unknown labels and predicates require review.

## Reading results

`sh tests/electron/check-suite.sh LOG STATUS` takes the saved stdout and the numeric shell status from the same invocation. Keep stderr separately. Main.js prints one report banner, a header with passed and total counts per group, PASS/FAIL rows with optional bracketed detail, a failure recap when needed, and one grand total between separator lines. The expected all-pass report has 18 groups and 241 checks. The checker matches row multiplicities, suite order, each numerator/denominator, recap and total.

| Exit | Meaning |
| --- | --- |
| 0 | Complete all-pass report and captured status 0. |
| 1 | Complete report containing measured failures, captured status 0 or 1. Inspect the raw failed rows and details. |
| 2 | Incomplete, filtered, malformed or contradictory evidence, unexpected status, or missing input. Preserve any individual failures for diagnosis. |

`git show "${pin}:runtime/js/electron/app.js"` shows app.exit posting app.quit and calling process.exit in Node. `git show "${pin}:runtime/host/main.m"` shows posix_spawn, the AppKit run loop and return 0. `git show "${pin}:runtime/host/EHApp.m"` shows native termination on app.quit or channel disconnect. Propagation of the child's failure status through the host is **UNVERIFIED**. The checker rejects a complete FAIL report even if the shell status is zero. Runtime stdout noise, multiline details whose framing is ambiguous, and real capture/flush behavior are **UNVERIFIED**. Keep original bytes when evidence cannot be parsed.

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
4. Check stdout and status with check-suite.sh, retain sanitized per-suite outcomes and exit information, and dispose of the guest including Keychain, pasteboard, screenshots, logs and Trash. Current runtime outcomes are **UNVERIFIED** for all 17 modules and teardown.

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
