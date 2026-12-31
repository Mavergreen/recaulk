# Electron Stage 2 measurements

## Genuine Electron

[Run 52160476272](https://github.com/Mavergreen/recaulk/actions/runs/52160476272)
ran the fixtures at `96c25003aa386f8f0a5b27e956a8aeb0ad1ec62b`.
The macOS job ran `python3 -B "$RUN" --record`
with Electron 28.3.3 and 44.12.2 and repeated the fuse checks on 44.12.2.
The recorded inputs and output digests are in
[expected/source.json](../../electron/tests/stage2/expected/source.json).

`questions.blank-popup.notes` shows one `did-finish-load` each for no argument,
an empty string and `about:blank`. Times from the request in milliseconds were
30, 22 and 22 on 28.3.3 and 28, 20 and 34 on 44.12.2. Both HTTP controls
finished. These are single samples. Electron 44 answered the stores question
but was still running at its 40-second exit limit.

On the development Mac, `wk_panels PORT DIR blank_finishes` originally saw
start and commit without finish in 1.5 seconds. Logging the three WebKit
delegate callbacks in a diagnostic build showed a nil navigation object
on each. The regression now requires the first blank document and the
following HTTP navigation to finish separately. It also checks immediate
replacement of the blank document. Timing parity is UNVERIFIED.

## Probe dispatches

The first two jobs stopped on Linux. Neither produced guest observations.
The evidence below comes from `gh run view RUN --repo Mavergreen/recaulk --log-failed`.

| Run | Failure | Correction |
|---|---|---|
| [52158800497](https://github.com/Mavergreen/recaulk/actions/runs/52158800497) | `test_it_always_exits_0` got 2 with an unwritable log | `36dbea9` applies the existing subshell fix from `33d23ba` |
| [52158926334](https://github.com/Mavergreen/recaulk/actions/runs/52158926334) | `test_this_machine_is_told_from_the_guest` raised `KeyError` for group 80 | `98b2ca0` reports unknown admin or console status when lookup fails. Neither qualifies a guest. |

## Mavericks guest results

The corrected [panes run](https://github.com/Mavergreen/recaulk/actions/runs/52162265453)
at `36dbea9` and [facts run](https://github.com/Mavergreen/recaulk/actions/runs/52162293945)
at `98b2ca0` both reached Aqua WebKit 9625.2.8.11.9.3. Both jobs failed.
For each checkout, retrieve the job log with
`gh api --allow-escape-sequences repos/Mavergreen/recaulk/actions/jobs/JOB/logs` and run
`python3 -B electron/tests/probes/judge.py LOG` on the guest output.
Job IDs were `161305351921` and `161305810660`, respectively.

### Panes

The judge reported `overlay: FAIL`. Both plain and SPI lost the release of a
held press (P2b) and sent Tab traversal keys to the app instead of the guest
(P4). P3 was inconclusive. The alternate layer configuration raised an
unrecognized selector exception for
`+[CATransaction setDefaultDisableRunLoopObserverCommits:]`.

P0 was INCONCLUSIVE in all three variants. The HTTP and HTTPS pages stayed
at `about: false`. Only the plain variant recorded a hit for the simulated
HTTPS page’s loopback script. No variant recorded a request for the HTTP
control.
The guest log names the non-loopback address 10.0.2.15. The packet filter's
block count rose from 11 to 191 across the entire panes run. The log does
not attribute those packets to P0. Why the control failed is UNVERIFIED.
No mixed-content setting or enforcement class follows from this run.

### P0 direct HTTP diagnostic

[Run 52214647246](https://github.com/Mavergreen/recaulk/actions/runs/52214647246/job/161475505402)
used `8f195c3`. After all pane probes finished, the Python client asked
both guest HTTP servers for the same HTML. Running
`grep -F 'panes: P0 HTTP control' LOG` on job `161475505402` gave

```text
panes: P0 HTTP control loop: page matched
panes: P0 HTTP control http: timeout: timed out
```

The loopback server was at `127.0.0.1:52073`. The guest's own
`10.0.2.15:52074` timed out with a one-second socket timeout.
This reproduces a retrieval failure outside WebKit. It does not
locate the timeout within the request or establish why it happened.
The packet filter was enabled. Its block count rose from 12 to 162
across the entire panes run, without attribution to any request.

Replaying `python3 -B electron/tests/probes/judge.py LOG` at that commit
gave P0 INCONCLUSIVE for plain, plist and SPI. None recorded an HTTP
control hit. The separate Python requests cannot satisfy the control.
The overlay failed again on held presses and Tab traversal. No class
can claim mixed-content enforcement from these results.

### Loopback control for P0

The driver binds every pane server to IPv4 loopback. Earlier runs through
52380107844 used a temporary hosts entry for `p0.recaulk.test`. The
next control uses `localhost.` with the trailing dot. No hosts edit is
needed. The packet filter stays in force. Lookup must return
`127.0.0.1` within 15 seconds. The only other accepted answers are
`::1` and `fe80::1` scoped to `lo0`. Failure leaves the other probes
available. See the windowless measurements below.

For each setting, the page must report an insecure HTTP context on
that name and run the control script, frame, fetch and XHR. A request
logged by the server alone cannot satisfy a positive control. The
served and simulated HTTPS pages must report secure contexts and
use the same target as their corresponding plain comparison. An
incomplete comparison cannot establish that a setting blocked a load.

[Run 52278708094](https://github.com/Mavergreen/recaulk/actions/runs/52278708094)
tested `6d767cd` on the disposable guest. To replay the result at that commit, run

```sh
gh api --allow-escape-sequences repos/Mavergreen/recaulk/actions/jobs/161685607184/logs > panes.log
grep -E 'ELECTRON-PROBE .*"mode": "lane"|panes: origins' panes.log
python3 -B electron/tests/probes/judge.py panes.log
```

The lane report at 11:21:36.010 UTC preceded the origins line at
11:21:39.570. Only the numeric loopback server started, on port 52277.
Both named HTTP and HTTPS origins were null. None of plain, plist or
SPI reached the WebKit control. All three were INCONCLUSIVE. The
overlay failed on held presses and Tab traversal.

The interval includes setup. It cannot distinguish a three-second
timeout from a lookup error or an unexpected address. The log also
does not confirm the hosts entry was added. The local driver now
reports setup and resolver outcomes separately. The cause and WebKit's
classification of the origin remain UNVERIFIED. No class is enabled.

[Run 52299282118](https://github.com/Mavergreen/recaulk/actions/runs/52299282118)
at `594e947` separated guest setup from lookup. Replay on that checkout with

```sh
gh api --allow-escape-sequences repos/Mavergreen/recaulk/actions/jobs/161755080880/logs > lookup.log
grep -E 'guest-run: added p0|pane_server: p0|panes: origins' lookup.log
python3 -B electron/tests/probes/judge.py lookup.log
```

At 13:27:02.982 UTC the guest reported `added p0.recaulk.test`.
At 13:27:06.419 the server reported `timed out after 3 s`. The loopback
server used port 52044. Both named origins were null and all three P0
settings were INCONCLUSIVE. The separate overlay verdict was FAIL.
P2b missed a release after a held press and P4 failed Tab traversal.

The lookup deadline prevented this measurement. The cause of the delay
and the eventual address set remain UNVERIFIED. The local driver now
logs elapsed time and allows 15 seconds within the existing 20-second
server startup limit. A simulated 3.2-second loopback answer failed the
old check and passed the new one. The exclusive IPv4 loopback requirement
and guest packet filter are unchanged.

### P0 with the 15-second lookup limit

[Run 52322622488](https://github.com/Mavergreen/recaulk/actions/runs/52322622488)
at `5959602` reached WebKit. To replay job 161839975723 on that checkout, run

```sh
gh api --allow-escape-sequences repos/Mavergreen/recaulk/actions/jobs/161839975723/logs > wait.log
grep -E 'guest-run: added p0|pane_server: p0|panes: origins|ELECTRON-PANE p0:|Errno 35' wait.log
python3 -B electron/tests/probes/judge.py wait.log
```

The guest added the alias. Lookup returned only `127.0.0.1` after 5.003 s.
WebKit classified the named HTTP control on port 52035 as insecure in
all three variants. The server saw each control page request, but none
of its resource requests. Each control reported zero of six checks settled.

| Variant | Served HTTPS | Simulated HTTPS | P0 verdict |
|---|---|---|---|
| plain | All six loaded | All six loaded | FAIL |
| plist | Five settled, none loaded | Five settled, none loaded | INCONCLUSIVE |
| spi | Five settled, none loaded | Five settled, none loaded | INCONCLUSIVE |

The lookup time measures the server process. The page probe in
`electron/tests/panes/probes.m` starts its own five-second wait when
it requests each page, then waits another 500 ms. The report has no
per-resource completion times. The reason for the unfinished checks
remains UNVERIFIED. Neither setting qualifies for enforcement.

The P4 plain Tab traversal failed. Later, while printing part 12 of 18
of P2b plain, `run_panes.py` raised `IOError: [Errno 35] Resource temporarily
unavailable`. The remaining probes did not run. The P0 reports preceded
that failure and each had its complete single part. A nonblocking pipe
reproduced errno 35 locally on Python 2.7. The local writer now resumes
from the last byte written. Running
`python3 -B electron/tests/panes/test_run_panes.py ReportTest` passed all
four tests, including a byte comparison with a slow reader. Run
52339404059 below exercised this writer in the guest.

The local probe now records `firstSeenMs` and `sampleMs` from the host
request and `startedMs` from the page's performance clock. Each resource's
`timing` records the first callback and its milliseconds since the page
script started. A null entry means no callback by `observedMs`. A load
event alone does not prove the script ran. The control gets 11 seconds
of polling and the two HTTPS pages get eight each. The existing
36-second watchdog still ends an overrun as incomplete.

`sh tests/electron/panes-build.sh` printed `panes-build OK`.
`node electron/tests/panes/test_p0.js` printed `P0 timing OK` with simulated
callbacks. Replaying both 52299282118 and 52322622488 with the updated
judge gave identical summary lines to their original judgments.

### P0 resource timings on Mavericks

[Run 52339404059](https://github.com/Mavergreen/recaulk/actions/runs/52339404059)
used `ac963ac39d4153e3c4c2cd689a50b5b211a0e10b`. From that checkout,
the replay exited 1 with `plain=FAIL plist=INCONCLUSIVE spi=INCONCLUSIVE`
for P0 and `overlay: FAIL`.

```sh
gh api --allow-escape-sequences repos/Mavergreen/recaulk/actions/jobs/161896272208/logs > resources.log
python3 -B electron/tests/probes/judge.py resources.log
grep -E 'pane_server: p0|ELECTRON-PANE p0:|Terminating app due to.*CATransaction' resources.log
```

The alias resolved only to `127.0.0.1` in 5.006 s. All three HTTP
controls reported `http: false`. The server recorded the page request
in each case and no control subresource request, even for the separately
addressed loopback script. Each page had published its state within
364 ms of the host request. No resource callback arrived before sampling.

| Variant | HTTP observation time since script start | Served HTTPS | Simulated HTTPS |
|---|---:|---|---|
| plain | 11,186 ms | All six loaded by 53 ms | All six loaded by 50 ms |
| plist | 11,223 ms | Frame pending at 8,340 ms | Frame pending at 8,366 ms |
| spi | 11,295 ms | Frame pending at 8,334 ms | Frame pending at 8,356 ms |

On the four HTTPS pages with settings enabled, the script, loopback
script, image and fetch reported errors. XHR reported `loadend` without
the expected data. Those five callbacks arrived within 31 ms. No resource
succeeded. The HTTP control and the missing frame callback leave both
settings unverified. No class qualifies for enforcement.

The guest emitted all 19 pane reports. The earlier pipe error did not
recur. P2b recorded a press without its release and P4 recorded Tab keys
going to the wrong view in both plain and spi. In the other-layers mode,
P2a, P2b, P3 and P7 aborted with an unrecognized
`+[CATransaction setDefaultDisableRunLoopObserverCommits:]` selector.
Their results are inconclusive.

The guest data cannot distinguish a script stopping during setup from
resource operations returning without a callback. The local page now
records successful DOM insertions, return from fetch and XHR send,
the first timer callback and document readiness. These are observations
of page execution only. Server requests and successful loads are checked
separately.

### P0 with HTTPS first

Run 52367263021 at `2b79aac` put the HTTP control second. Replaying
job 161988820943 with `python3 -B electron/tests/probes/judge.py setup-raw.log`
returned 1. The overlay failed again, including P2b and P4. Reading the
three P0 records with `verify_panes.joined` gave the following results.

| Variant | First HTTP timer | HTTP observation | HTTP callbacks | Served HTTPS callbacks |
| --- | ---: | ---: | ---: | ---: |
| plain | 16 ms | 11,276 ms | 0/6 | 6/6 |
| plist | 15 ms | 11,304 ms | 0/6 | 5/6 |
| spi | 15 ms | 11,273 ms | 0/6 | 5/6 |

On all three HTTP pages, setup recorded all six operations and no
exception. The document was still `loading` at the sample. The server
recorded the control document and no control subresource requests,
even for the script targeting the numeric loopback address. The stall
stayed with HTTP when page order changed.

Plain HTTPS loaded all six resources within 75 ms. For both settings,
the frame callback remained pending and none of the six loads succeeded.
P0 therefore still fails in plain mode and is inconclusive for both
settings. What prevented the HTTP requests remains UNVERIFIED.

### P0 with a second HTTP document at the same origin

[Run 52380107844](https://github.com/Mavergreen/recaulk/actions/runs/52380107844)
used `537796a`. Replaying the guest job returned 1. P0 was FAIL for
plain and INCONCLUSIVE for plist and spi. The overlay failed P2b and P4.

```sh
gh api --allow-escape-sequences repos/Mavergreen/recaulk/actions/jobs/162036232553/logs > document.log
python3 -B electron/tests/probes/judge.py document.log
grep -E 'ELECTRON-PANE p0:|P0 HTTP control' document.log
```

All three HTTP controls reported an insecure context, reached the final
inline script and recorded six launches without a setup error. The HTTP
server saw the document but none of its subresource requests.

| Variant | Observed for | Navigation responseEnd | DOMContentLoaded | State | Callbacks |
| --- | ---: | ---: | --- | --- | ---: |
| plain | 11,286 ms | 0 ms | no | loading | 0/6 |
| plist | 11,290 ms | 0 ms | no | loading | 0/6 |
| spi | 11,259 ms | 44 ms | yes | interactive | 0/6 |

Only in plain mode, after the three required checks, the probe supplied
the same HTML with `loadSimulatedRequest:responseHTMLString:` at the
same `http://p0.recaulk.test:52036` origin in a fresh view. The page
reported `http: false` again. The servers recorded all six requests with
the separate `httpReplay` tag. All six succeeded within 57 ms. Direct
retrieval from Python after all the pane checks matched the page on both
the named server and the numeric loopback server.

This narrows the stall to the tested document load path. The plain replay
shows that this insecure origin can load the resources. It supplies no
evidence for either setting. The spi result also shows that reaching
DOMContentLoaded alone was insufficient. A zero responseEnd does not
establish that the server failed to finish the response.

Plain served HTTPS loaded all six resources within 80 ms. On both HTTPS
pages with each setting, five callbacks arrived without a successful
load. The frame callback was still missing after eight seconds. The
reason remains UNVERIFIED. Neither the HTTP replay nor silence from
the frame counts as evidence of enforcement.

### Windowless P0 comparison on 10.9.5

Local measurements used Aqua WebKit 9625.2.8.11.9.3, nonpersistent
stores, a fresh view per page and temporary Python servers listening on
`127.0.0.1`. The guest comparison follows below.

```sh
for py in /usr/bin/python2.7 python3
do
    "$py" -c 'import socket; print(set(r[4] for r in socket.getaddrinfo("localhost.",80)))'
done
python3 -c 'import socket; print(socket.if_nametoindex("lo0"))'
```

Both returned IPv4 loopback and `::1`. Python 2.7.5 also returned
`('fe80::1%lo0', 80, 0, 1)`. Python 3.15.3 returned
`('fe80::1', 80, 0, 1)` and reported 1 for the loopback interface.

The following commands used local diagnostic drivers outside the
guest package. They read the P0 page from this tree.

```sh
/usr/bin/python2.7 -B "$L/run.py" localhost localhost.
/usr/bin/python2.7 -B "$L/frame.py"
python3 -Bu "$L/local-tls.py"
```

HTTP on `localhost` reported a secure context. HTTP on `localhost.`
reported an insecure context and loaded all six resources in both
variants. The final comparison recorded these results from the page
and the request log. Times are milliseconds since the page started
its checks.

| Page | Setting | Callbacks | Resource requests | Frame timing entries | Observed ms |
| --- | --- | ---: | ---: | ---: | ---: |
| Served HTTPS | plain | 6 | 6 | 1 | 382 |
| HTTP control | plain | 6 | 6 | 1 | 442 |
| Simulated HTTPS | plain | 6 | 6 | 1 | 462 |
| Served HTTPS | plist | 5 | 0 | 0 | 8864 |
| HTTP control | plist | 6 | 6 | 1 | 360 |
| Simulated HTTPS | plist | 5 | 0 | 0 | 8714 |

On both plist HTTPS pages, the parent load event fired and the
connected frame retained its requested URL. Its document was complete
at `about:blank`. No frame callback arrived. In a separate plain
comparison, holding the frame response left the parent interactive at
two seconds. Closing the connection without a response left a completed
parent and blank frame, but the server recorded the request. That
request is a failure even if the child stays blank.

Before the completion rule changed, the local `judge_p0` replay gave
FAIL for plain and INCONCLUSIVE for plist. The revised rule accepts a
missing frame callback only on a secure plist or spi page targeting
the dotted localhost control. The host and page must each observe at
least eight seconds. All six operations must start, five other callbacks
must arrive, and the page must finish parsing and fire its load event.
The connected frame must retain the expected URL and show a complete
`about:blank` document with zero resource timing entries.

The request logs for both variants must be intact. Each HTTP control
and the matching plain HTTPS page must load all six resources, with
both a frame load callback and a server record for the frame. A frame
request from a secure page fails even when the page report is lost.
Only plain can replay the stalled HTTP control. The verifier records
the blank frame separately and leaves the callback count at five.

Replaying the same samples with the local diagnostic driver gave
`plain FAIL` and `plist PASS` on both Python versions.

```sh
/usr/bin/python2.7 -B "$L/measure.py" "$L/loop-aeqrq7cz"
python3 -B "$L/measure.py" "$L/loop-aeqrq7cz"
```

This comparison covers the local page evidence only. The cause of
the older stalls remains UNVERIFIED.

### P0 guest comparison with dotted localhost

[Run 52398222534](https://github.com/Mavergreen/recaulk/actions/runs/52398222534)
used `a04f08f`. Replay at that commit with

```sh
gh api --allow-escape-sequences repos/Mavergreen/recaulk/actions/jobs/162092623645/logs > dotted.log
python3 -B electron/tests/probes/judge.py dotted.log
grep -E 'localhost[.] addresses|ELECTRON-PANE-VERDICT p0:' dotted.log
```

The judge reported `p0: plain=FAIL plist=PASS spi=PASS`. It exited 1
for the separate overlay failure. P2b lost the release after a held
press and P4 sent tab traversal to the wrong view. P3 was inconclusive.

On Aqua WebKit 9625.2.8.11.9.3, the resolver returned all three loopback
addresses in 0.001 s. All three controls at `http://localhost.:52037`
reported `http: false`, loaded six resources and recorded six requests.
Both HTTPS pages reported `https: true`. Reading the P0 records with
`verify_panes.joined` gave these counts and page observation times.

| Variant | HTTPS source | Callbacks | Successful loads | Resource requests | Observed ms |
| --- | --- | ---: | ---: | ---: | ---: |
| plain | served | 6 | 6 | 6 | 555 |
| plain | simulated | 6 | 6 | 6 | 541 |
| plist | served | 5 | 0 | 0 | 8154 |
| plist | simulated | 5 | 0 | 0 | 8335 |
| spi | served | 5 | 0 | 0 | 8231 |
| spi | simulated | 5 | 0 | 0 | 8332 |

The four blank frames met the completion rule. All three request
logs were intact. The plist variant set only
`AquaWebKitSDKAlignedBehaviors.BlockOrUpgradeMixedContent` to true.
This establishes the behavior for the probe. The converted runtime
still needs separate acceptance evidence.

The additional script-and-image fixture uses the same raw log. It
requires successful script and image loads and server requests on
both plain secure pages and the insecure controls. With the setting,
the same secure pages must report errors and the server must see
neither request. This is stricter than the general P0 image check.

```sh
python3 -B electron/tests/panes/mixed_content.py dotted.log
```

At `d30596e` the command reported `mixed-content fixture: PASS` for
52398222534 and `INCOMPLETE` for 52380107844. Python 2.7 gave the same
results.

### What changes at the launcher's SDK

The guest P0 executable names SDK 10.9. The launcher names SDK 10.11.
On the local 10.9.5 machine, two more windowless comparisons used
the same P0 page, temporary loopback servers and a minimum OS of 10.9.
The following commands refer to the local diagnostic drivers.

```sh
sh "$L/compile11.sh"
python3 -Bu "$L/sdk11.py"
sh "$L/compile-off.sh"
python3 -Bu "$L/sdk-pair.py"
otool -l "$app/Contents/MacOS/mini" | grep -A3 LC_VERSION_MIN_MACOSX
/usr/libexec/PlistBuddy -c 'Print AquaWebKitSDKAlignedBehaviors:BlockOrUpgradeMixedContent' "$app/Contents/Info.plist"
```

Each HTTP control loaded all six resources. Each cell below counts
HTTP resource requests from the secure page. Successful loads matched
the request count in each case.

| SDK | Bundle key | Launch | Served HTTPS | Simulated HTTPS |
| --- | --- | --- | ---: | ---: |
| 10.9 | absent | direct | 6 | 6 |
| 10.9 | true | direct | 0 | 0 |
| 10.9 | true | link to executable | 6 | 6 |
| 10.11 | absent | direct | 0 | 0 |
| 10.11 | true | direct | 0 | 0 |
| 10.11 | false | direct | 6 | 6 |
| 10.11 | true | link to executable | 0 | 0 |
| 10.11 | false | link to executable | 0 | 0 |

At SDK 10.11 the negative control for a direct launch is an explicit
false value. Removing the key did not reproduce the SDK 10.9 result.
For links the two observations with the opposite setting matched the
SDK default. These tests cover the P0 page and its specific hosts.
They do not establish how other image URLs or WebSockets behave.

### Facts

The judge reported `stage2-facts: INCOMPLETE`. The fresh user check passed.

| Check | Observation |
|---|---|
| F3 | 1,000 message pairs in order. The reversed control detected the first mismatch. |
| F6 | All 50 posted drags entered and dropped within 11 ms of entry. The view found 10 of 10 immediate paths and 0 of 3 late paths. |
| F7 | History passed. Unreadable state left zero entries without an error. |
| Leak | 100 views closed, zero web processes left, 0.5 MB total growth. The open control counted 10. |
| F1 | 55 Chpg and 45 Cphg loads before signal 11. Restoration and page refusal remain UNVERIFIED. |
| F2, F4, F5, F8–F10, F12–F15, P1, P5, P6 | Signal 11. P5 recorded 13 attempts with zero accepted before losing the twins and main-frame controls. |
| F11, F16 | The judge rejected numeric `1` for `main_thread` and `commit`. Neither row passed. |

The log contains no stack trace for these signals. The probes passed nil
as the page world to WebKit. With nonnull annotations, compiling the old
`facts.m` with Clang 22 and `-Werror -fsyntax-only` reported 31 errors.
The same check passed after supplying the world explicitly.
P5 also used a dictionary value after navigation
could replace it. Whether correcting those defects resolves the crashes is
UNVERIFIED. The original verdicts stand until a new run.

### Facts after the probe fixes

[Run 52170335420](https://github.com/Mavergreen/recaulk/actions/runs/52170335420)
used `ac7fdaba15095fac777e559a4e2a7faab7f7b0b0` on `electron-s2-probes`.
The six probe files match `79f9ff1`. With that probe checkout, the commands
below returned `stage2-facts: FAIL P6 (stops Task 17)` and `fresh-user: PASS`.

```sh
gh api --allow-escape-sequences repos/Mavergreen/recaulk/actions/jobs/161331174990/logs > facts.log
python3 -B electron/tests/probes/judge.py facts.log
```

All F1–F16 rows, P1, P5 and Leak passed on Aqua WebKit 9625.2.8.11.9.3.
No probe crashed. A passing observation row can still show a difference
from Electron.

| Check | Evidence and consequence |
|---|---|
| P6 | The cookie set through `document.cookie` was absent on readback for `eapp://bundle`. HTTP and HTTPS returned it. The foreign page could not read the resource and another session could not load it. Scheme privileges stay refused. This blocks Paseo’s required scheme. |
| P1 | Cookies, local storage, IndexedDB, caches, service workers and HTTP credentials passed separation and relaunch checks. Public clearing left the store’s own credentials behind. Credential clearing is partial. |
| P5 | Address and origin alone accepted a token from an identical sibling frame. Asking the sending frame distinguished the two, including after navigation. The pane failures still block A4. |
| F1, F3, Leak | Both claim orders over 100 loads, 12 same-site restores, 1,000 ordered message pairs and zero remaining web processes after closing 100 views. No cross-site restore was observed. |
| F2 | Every sent closing post arrived. Cross-site visibility change and page hide arrived after the next commit. Closing prompts returned null. The loaded control got an answer. No beforeunload send was observed on any path, and neither navigation sent unload. Saving from those absent events remains UNVERIFIED. |
| F4–F8 | Windowless operation and child controls passed. A blank child ran script. All 50 drops arrived within 25 ms of entry. Immediate paths succeeded 10/10 and late paths 0/3. History round-tripped and a restored page kept its script state. |
| F9–F13 | Page eval was blocked while isolated scripts ran. A file page displayed another image but could not fetch another file, a partial result where Electron permits it. Download progress ran on the main thread. Notifications were denied. Document replacement reinjected scripts without a commit. |
| F14–F16 | Encoded text survived both Japanese encodings. The synchronous call ended fullscreen and pointer lock but left the tested popup menu open. The sandboxed page could not claim the bridge. |

## Local compatibility decisions

On 2026-12-27 the maintainer approved identified stores for the kinds P1
measured, with **partial credential clearing**. The runtime warns that
`session.clearAuthCache()` may leave HTTP credentials in use. Its existing
`entry-used` observation identifies the API. C0 retains its original inventory
and refuses named persistent partitions. A future class must explicitly list
`persist` and pass its fixtures before an app can use this feature.

The `stores` answers from the genuine Electron command above agree for
28.3.3 and 44.12.2. Bare `persist:` returned the default session.
`persist:Name` and `persist:name` returned distinct sessions, yet both
read the cookie written through the first spelling. The composed and
decomposed Unicode names did not share that cookie. Session handlers
therefore use exact names while identified stores use the existing ASCII
case folding. Receipt matching still uses the exact requested partition
or the name of the supplied session, including `""` for the default session.

The maintainer also approved documenting closing `sendSync` as **partial**
in future classes only where delivery is verified. F2 measured the post to
the host. The full converted app must still demonstrate delivery to its
handler. The missing beforeunload case carries no delivery guarantee.

## Local bridge measurements on 2026-12-28

On Aqua WebKit 9625.2.8.11.9.3, running
`sh electron/tests/unit/run-unit.sh BINDIR wk_bridge` with guest flags
unset reported 50 PASS and four NOTRUN. Three require a disposable guest
(page process termination, paste and closed views). The fourth was a
partial result for file fetch. Run C requires every case to pass.

The 8 MiB round trips preserved the byte array. The test printed
`true,true,1728,1182` for equality and elapsed milliseconds via
`sendSync` and `invoke` respectively. These are single samples through
the bridge test host. Both `pagehide` and `beforeunload` sent once,
threw for lack of a synchronous answer and produced one observation each.

On the same machine, `sh tests/electron/core-build.sh` reported 17 tests
OK and strict Objective-C compatibility BLOCKED. The three
`messages_reach_the_app_once` tests run a hidden window in the test core
with a Node handler. On navigation to another file, reload and window
close, the loaded control received 42. The first document sent one
`beforeunload` and one `pagehide` save. Each reached the app once with
the original frame identity. Both calls threw for lack of an answer.
The app reported its counts at `will-quit`. With the fallback
`host.post('sync-unanswered', ...message)` removed in a scratch copy,
all three tests failed with empty save lists. These local observations
do not establish delivery in a converted app on the guest.

### Which closing events reached the app

A scratch copy of the core tests used the recorded
`fixtures/questions/preloads/closing.js` unchanged. It tagged the first
document via the `way` handler and compared the frame of each `closing`
message with that document's frame. Running
`python3 -B measure-closing.py -k messages_reach` four times with the
test loader gave the same results each time. The diagnostic used hidden
file pages. The genuine fixture used HTTP pages.

| Action | Local app received | Electron 28.3.3 and 44.12.2 received |
|---|---|---|
| Same-site navigation or window close | beforeunload, pagehide, visibilitychange | All four |
| Reload | beforeunload, pagehide, visibilitychange, unload | All four |
| Destroy | None | None |

Every local call observed by the app also produced a report from the
preload that the call threw. An absent event carries no delivery guarantee.
Inspect the recorded Electron replies from the repository root with

```sh
python3 - <<'PY'
import json
for version in ('28.3.3', '44.12.2'):
    with open('electron/tests/stage2/expected/' + version + '.json') as source:
        notes = json.load(source)['questions']['closing']['notes']
    for action, result in notes.items():
        print(version, action, result['the page was answered, and could still send'])
PY
```

Both versions returned `answer to` followed by the event name for each
of the four events on navigation, reload and close.

### File reads

To compare file reads with the recorded Electron run above, run

```sh
python3 - <<'PY'
import glob, json
for path in sorted(glob.glob("electron/tests/stage2/expected/[24]*json")):
    with open(path) as source:
        row = json.load(source)["questions"]["fetch-file"]["notes"]["from a file: page"]
    print(path, row["json"], row["XMLHttpRequest"])
PY
```

Electron 28.3.3 and 44.12.2 returned status 200 for the JSON file
and read the text file by XHR. With file privileges disabled, 44.12.2
rejected both reads. The local bridge printed `TypeError: Load failed`
for fetch and `refused` for XHR. This limits apps that rely on the
default file privileges. No change to file access or acceptance follows
from this measurement.

## Acceptance

Run C is UNVERIFIED. Its unit report must include both reply timings
in order for `main_process`, `download_race`, `window_race` and the
WebKit1 `engine`. Running the following from `electron/tests/stage2`
checks collection, omissions, duplication and ordering.

```sh
python3 -B -m unittest test_final_units test_verify_final
```

The local engine tests use memory only. P1 measured
WebKit directly. The guest-only `named-stores` fixture runs the engine
in five processes. It checks two named stores, a case alias and the default
store for cookies, local storage, IndexedDB, Cache Storage and service workers.
Two processes must overlap. A missing write leaves its dependent read
inconclusive. HTTP credentials remain outside this fixture.

Relaunch, clearing and concurrent instances through
the converted runtime still need a disposable guest. The fixture table is not an enforcement claim.
Only guest observations can establish persistent storage isolation, real
drops, page-process recovery, or the complete launcher-to-page path.

## Objective-C compatibility

The strict check remains open. On 2026-12-27 the pinned Drydock 0.16.0
printed usage without an overlay option for `drydock-objc analyze --help`.
A local development build identified as `drydock-0.8.1-objc-src-ab4f2e5599cb6f2c`
could read the Aqua WebKit 9625.2.8.11.9.3 overlay. These diagnostic runs
used `drydock-objc analyze --mode strict --artifact IMAGE --root TREE
--references REF --overlay OVERLAY --report REPORT`. The core additionally
used `--dsym core.dylib.dSYM --dependency-map MAP` with the two pinned
libraries and their dependencies staged under the installation prefixes.
No source build evidence or exceptions were supplied.

| Image | Exit | Findings |
| --- | --- | --- |
| Loader built with I1-C0, SHA-256 `5a25fa0efe7b3f9e345fdaf3918851a5baecea78f5ce8c303c5cdf8a9ed2991f` | 0 | None |
| Stage 2 core, SHA-256 `88974b6ff1b7147209b5142ec0ec10842174283104cca6d5e03a9a58935fcede` | 1 | 3,065 supported, 3,632 unresolved, one private selector |

The private call was `[super paste:sender]` in `-[EHWKPage paste:]`.
The override registers file paths before WebKit handles the paste.
The analyzer left the `_close` calls unresolved. The count of private
calls can change as receiver types become known.

Run C 52844626950 later passed both paths on Mavericks. The direct
call still requires a decision. No additional exception is approved.
Run C requires separate results for the editing command
(`pasted_files_are_noted`) and the application menu
(`menu_pasted_files_are_noted`). Each runs in its own process in the
disposable guest's fresh account, with a scratch home and an active
window. The menu case uses the host's Paste role with a nil target.
Both require the preload to report the pasted file's exact path.
The ordinary windowless driver substitutes a private pasteboard and
suppresses window activation, so it cannot establish either result.

Locally, both `wk_bridge --guest-paste menu` and
`wk_bridge --guest-paste command` returned 2 with guest flags unset.
`sh tests/electron/outside.sh` printed `outside OK`.
`sh electron/tests/unit/run-unit.sh BINDIR wk_bridge` reported 50 PASS
and five NOTRUN, including both paste cases. The 19 final verifier
tests passed under Python 2.7 and Python 3, including removal of
either case from both the report and the inventory.

Repeat strict analysis with the pinned tool once it supports the overlay,
with matching build evidence and the final installation layout.

### Core at 193d0c6 with build evidence

On 2026-12-28 the same development analyzer ran on a fresh build from
`sh build/electron-core.sh OUT 20261228.1 NODE`. The unstripped core's
SHA-256 was `c22c01f9ba4d49fdd659f457f50b13a067af6dc78d832acc2336a804e2e438b5`.
With the installed dependencies staged as above, the diagnostic used

```sh
drydock-objc evidence --artifact "$C" --prestrip "$C" --source-root "$PWD/electron" \
  --references "$REF" --overlay "$OVERLAY" --output "$EVIDENCE"
drydock-objc analyze --artifact "$C" --root "$VOLUME" --references "$REF" \
  --overlay "$OVERLAY" --dsym "$C.dSYM" --dependency-map "$MAP" \
  --source-root "$PWD/electron" --build-evidence "$EVIDENCE" --mode strict --report "$REPORT"
```

Using separate evidence for Aqua WebKit 9625.2.8.11.9.3 and 9625.2.8.11.9.4
(Drydock 67fd324 and f27e5aa respectively), both analyses exited 1.
Comparing `findings` by `id` gave identical verdicts at all 6,776 sites.
3,102 were supported, 3,673 unresolved and one private (`paste:`).
The proof text differed at 802 sites. The command handler
`-[EHApp resultForCommand:payload:error:]` accounted for 878 unresolved
calls. No exceptions were supplied.

A separate two-function dylib built with the same SDK and optimization
tested allocation by `NSClassFromString(@"WKWebView")` and through a
weak import with a nil check. The same evidence and analysis commands
on the .3 overlay, omitting the dependency map for this small dylib,
reported `alloc` unresolved by name and supported through the weak import.
Both left `initWithFrame:configuration:` and `_close` unresolved. The core
uses the weak import. This remains a diagnostic result. The pinned
tool and the strict compatibility requirement are unchanged.

### Source receipts and the certificate trust panel

On 2026-12-28 the development analyzer at Drydock checkout
`f7d03eef7f22154ad9e56dfef436ad269800b4ea` (executable SHA-256
`cc0cd7284fc1c1d0cde143792ea4416b59f0c047330ace0af80bea1edcedcafb`)
stopped on the original core above with exit 4, five indirect Objective-C
entry errors and two unclassified imports of `_objc_copyStruct`.
It produced no call verdicts. The same errors appeared at the same
addresses on a separate build from `d3cc4ef` at `-O1` with a source receipt.

For this diagnostic, preprocess each Objective-C source from
`build/electron-core.sh` to its own `.m` file with `clang -E -P`, preserving
the target, SDK, defines and includes. The following second compilation
at `-Os` (also used for preprocessing) removed the five indirect entry
errors. The C compilation, link, and dSYM steps stayed as in the script.

```sh
"$CL/bin/clang" --target=x86_64-apple-macos10.9 -isysroot "$SDK" \
  -fblocks -fno-objc-arc -Os -gdwarf-5 -grecord-command-line \
  -mllvm -enable-tail-merge=0 -mllvm -sink-common-insts=0 \
  -fvisibility=hidden -w -c "$unit" -o "$object"
# From the directory containing the 19 preprocessed files
set --
for unit in *.m; do set -- "$@" --unit "$unit"; done
drydock-objc own-receipt --clang-prefix "$CL" --sdk "$SDK" "$@" --output "$RECEIPT"
```

Run the evidence and strict analysis commands above with the preprocessed
directory as the source root and add `--own-source-receipt "$RECEIPT"` to
analysis. With or without the receipt, analysis exited 4. On the optimized
`d3cc4ef` build, `llvm-symbolizer --obj="$DWARF" 0x3de0b 0x3de33` located
the imports in the generated getter and setter of `EHViewConfiguration.frame`.
The same two errors still stopped analysis of the optimized `fd9e9e0` core.

Only in a separate, never-executed source copy, declaring that property
`nonatomic` let the analyzer reach the remaining calls. The production
property stays atomic. This experiment cannot establish compatibility of
the production binary.

The receipt bound all 19 Objective-C units. Analysis flagged
`-[SFCertificateTrustPanel window]` as unsupported. On 10.9.5 a small
program linked with `-lobjc` loaded SecurityInterface with `dlopen`,
looked up the class with `objc_getClass` and walked `class_getSuperclass`.
It reported `SFCertificateTrustPanel → SFCertificatePanel → NSPanel →
NSWindow`. `class_getInstanceMethod(cls, sel_registerName("window"))`
returned null. Compiling the old call against the 10.9 SDK declaration
with `-Werror` failed. At `fd9e9e0` the sheet passes the panel directly.
`sh tests/electron/outside.sh` and `sh tests/electron/core-build.sh`
passed, including 17 isolated core tests. Actual dialog interaction remains
UNVERIFIED.

Repeating the scratch experiment at `fd9e9e0` removed that unsupported
call. Strict analysis exited 1. The .3 and .4 overlays agreed on 6,739
site verdicts. With the receipt, 6,017 were supported, 715 unresolved
and seven classified private (three `_close`, one `paste:`, three
`WKDownload.progress`). Without the receipt the .3 analyzer left 3,624
unresolved.

The progress classification needs review. On Aqua WebKit 9625.2.8.11.9.3,
`grep -A3 '@protocol NSProgressReporting' /System/Library/Frameworks/WebKit.framework/Headers/WKFoundation.h`
showed a readonly `progress` property. The installed `WKDownload.h`
declares conformance. After loading WebKit, a runtime check with
`class_conformsToProtocol` returned true for that class and protocol.
Both `class_getInstanceMethod` and
`protocol_getMethodDescription(protocol, selector, YES, YES)` found
`progress`. No exceptions were added.

### Diagnostic analyzer and overlay trial

On 2026-12-28, repeating the strict command above with the experimental
analyzer (SHA-256 from `shasum -a 256`,
`43a919115c58c2738ce208ec441877a842a7a31372626ba0125cf1fbdb0d266b`)
and a trial .4 overlay bound all 19 Objective-C units. The analyzer
classified the atomic accessor import. The trial overlay supplied the
missing NSProgressReporting declarations. Comparing the two reports for
the same atomic core at `fd9e9e0` by site showed that only the three
`WKDownload.progress` verdicts changed, all to supported.

Each diagnostic below used the preprocessed build and receipt commands
above. Each returned exit 1 with zero analysis errors.

| Core source | Supported on 10.9 | Unresolved | Private |
| --- | ---: | ---: | ---: |
| `fd9e9e0` | 6,020 | 715 | 4 |
| `75033fc` with explicit loop bodies | 6,052 | 683 | 4 |
| `75033fc` with the runtime changes in `2da60db` | 6,080 | 651 | 4 |
| `930a83d` | 6,113 | 618 | 4 |
| `7b2afa1` | 6,131 | 600 | 4 |
| `24d6926` | 6,134 | 600 | 4 |
| `8aa4d64` | 6,145 | 589 | 4 |
| `37dd693` | 6,170 | 564 | 4 |
| `ac9d49b` | 6,194 | 540 | 4 |

The build with the runtime changes in `2da60db` has four fewer sites
than the preceding build and different machine code. Grouping
by function, selector and verdict showed no new unresolved or private
calls. Three `_close` calls and one `paste:` remain private. These trials
leave the pinned tools, atomic property and acceptance rules unchanged.

Comparing the reports by site found 33 changes among 6,735 sites at
`930a83d` and another 18 at `7b2afa1`, all from unresolved to supported.
The first scratch build for the latter used a longer path. The path
to EHChannel.m appeared in `strings core.dylib` and `otool -l` showed
the literal section shifted by 16 bytes. With equal-length build paths,
the 385,167 bytes of `__text` had the same SHA-256 across all three builds,
`2ee02f258201fc0c6fe63682d022b32cf2297a840940475ad9fee309dd3b81d7`.

On 2026-12-30 the same diagnostic commands bound 19 units in each
of the last four builds. Comparing the 6,738 findings by address,
function, selector and verdict, including repeated entries, showed
60 changes from unresolved to supported. Keeping the dictionary type
after a class check resolved 11 reads. Explicit loop bodies resolved
40 enumeration calls. At nine more sites, the old source receipt had
both a possible loop continuation and a message at the same location.
The checker now identified that message. No private verdict changed.

The SHA-256 of the 385,244 bytes in the Mach-O `__text` section matched
in those four builds, `d3f0f86d4f0d08f1c8b869c46ff04e1c5a6e13678e55a0cc565764c4de262743`.
Running `sh tests/electron/acceptance-host.sh` and
`sh tests/electron/core-build.sh` at each of the three changes passed
23 host and 19 core tests. Strict compatibility remains blocked.

### Launcher and receipt checks

Selecting `stage2-final` adds a converted-shape app. Its executable is a
copy of the reviewed launcher. The sibling test runtime uses the loader
tests' C=1 content, a file in place of a dialog and the core tests'
stand-ins. The installed runtime takes precedence, so the fixture reports
INCOMPLETE if it is present. Only the fixture uses the private copy of
Node and libcxx22 from the build pins. The WebKit1 baseline keeps its own
Node release.

Each attempt starts from a fresh copy. With the valid test receipt the
loader must record `launched`, the app must record entry and readiness,
and the process must exit successfully. Removing the receipt or damaging
its digest must give the corresponding refusal and exit 78. Seeing the
app start in either case fails the check, even if another attempt is
incomplete. The immutable launcher and file layout are under test here.
Production C=0 still refuses every app. Guest execution is UNVERIFIED.

At `12d5f10` the loader also requires this entry in the resolved
app's `Contents/Info.plist` before opening the core.

```xml
<key>AquaWebKitSDKAlignedBehaviors</key>
<dict>
    <key>BlockOrUpgradeMixedContent</key>
    <true/>
</dict>
```

`sh tests/electron/loader.sh` passed all 32 loader cases on 10.9.5.
The setting case includes direct and linked starts, absent and false
values, malformed containers, a string and the integer 1. Only the
Boolean true satisfies the requirement. `sh tests/electron/core-build.sh`
also passed its 17 tests. These use stand-ins.

Run C checks the ten fixture plists at build time. Two additional
fresh copies of the valid launcher fixture omit the dictionary or set
the flag to false. The `mixed-content-setting` row requires a valid
control launch and both named refusals with exit 78 and no app entry.
The receipt checks retain their own verdict.

### Cross-app storage

Run C also builds two test apps with different bundle identifiers.
They share a home, a loopback origin and the same frozen launcher.
Each writes a random value to its own cookie and local-storage key.
The fixture checks both keys on every launch, including the second
app's initial write. Both apps relaunch before and after replacing
the test runtime with one built from test content revision 2.

The verifier requires the same observed origin, stable receipts,
a launch observation naming each content revision and successful
write controls. An observed leak fails the affected direction even
when a later launch is missing. Real identified stores require the
disposable guest marker, both guest flags and the fresh probe account.
Ordinary core tests continue to use memory.

Guest results remain UNVERIFIED. These checks do not measure Keychain
isolation or enable any compatibility class in production.

### Named stores in a converted app

The separate `converted-named-stores` check launches one test app five
times under the fresh guest account. It seeds two named partitions and
the default store, then runs two instances together. Each instance records
the other process ID. Both finish their initial reads before either writes,
and both stay alive until both writes finish. The fourth launch clears
`persist:one` through its case alias `persist:ONE`. The fifth checks that
the clear persisted and the other two stores retained their values.

The verifier checks cookies, local storage, IndexedDB, caches and service
workers against successful writes. Missing controls leave the relevant
reads incomplete. The check also requires the same receipt across all five
launches and observations for all 15 windows. Run C 52844626950 passed
this check. HTTP credential clearing is outside its scope.

### Converted fixture apps

The acceptance build stages the same fixture sources as the genuine
recordings in six bundles. Each has a synthetic receipt for one class
and one pinned Electron version. Only the guest test libraries use the
fixture references. Each version runs 42 checks in five class and
creation-kind combinations, with two additional storage relaunches.

The driver checks the app's version, slug and step and requires host
observations of the requested class and creation kind. A storage pair
shares a home, port and token. Popup fixtures choose their own port.
The driver takes that number from the fixture server's page URL and
checks the page's answer separately. Missing observations leave the
corresponding check incomplete.

For the A3 popup check, the driver also requires a host observation of
the control window followed by refusal of `webviewTag`. Whether the app
sees an exception or a null result remains UNVERIFIED on Mavericks.

The signing exception requires the unsigned diagnostic and exit status
for both launchers, matched to the hashes observed at launch. On the
build Mac, `/usr/bin/codesign -dv` on each storage app's Contents/MacOS/z
exited 1 with `code object is not signed at all`. The guest diagnostic
is UNVERIFIED. This exception leaves Keychain isolation unverified.

The converted fixture remains UNVERIFIED. P0 passed with the plist
setting in 52398222534. The converted app has two separate controls
to establish. Its session ignores `setCertificateVerifyProc`. In a
windowless SDK 10.11 comparison on 10.9.5, running the P0 page with
the plist setting and default certificate handling (`sh compile-default.sh`
then `python3 -Bu default-trust.py` in the local windowless experiment)
gave `NSURLErrorDomain -1202` and `plist served NO PAGE`. The HTTP
control loaded six resources. The fixture also needs HTTP from its
machine's non-loopback address, where the earlier direct retrieval
timed out in 52214647246. Neither result establishes how the converted
app behaves in the guest.

### Local fixture checks on 2026-12-28

On 10.9.5 with Node 24.24.0, `sh tests/electron-fixture-flows.sh` under
a sandbox denying IP networking passed 30 tests. The stand-in carries
HTTP and TLS over Unix sockets and preserves the origins seen by each
page. This check exercises fixture logic only.

The Run C verifier checks the reference and positive controls first.
A wrong claim then fails the fixture even when another claim is missing.
A missing claim alone leaves it incomplete. Duplicate JSON fields and
nonfinite numbers invalidate the observation. Both Python 2.7 and 3
passed the 79 local acceptance checks. The packaged verifier reported
INCOMPLETE for an empty log and FAIL for a recorded host failure.

### A3 embedder

A window accepted with `webviewTag: true` still cannot create a guest.
The private world checks HTML `<webview>` elements inserted into the main
document. It logs an error, dispatches an `error` event on the element
and reports the attempt without its attributes. The engine records
`api:WebviewTag@renderer` once per setup. A later insertion can signal
another error. Shadow trees and subframes are outside this check.

On the development Mac, with a temporary home and no window,
`wk_bridge 0 DIR tokens_and_worlds joined_text webview_attach_refused private_world_beats`
reported Aqua WebKit 9625.2.8.11.9.3 and four PASS lines. The attachment
case covered a parser insertion and a detached form with named controls,
with the preference off and on. The stand-in engine received the complete
accepted preferences in `sh tests/electron/acceptance-host.sh` (21 passed).
With `sh tests/electron/core-build.sh` all 14 local core tests passed.
An A3 fixture loaded through the test loader, Node and WebKit received
the error and recorded one renderer entry and only the embedder creation.
These tests use stand-ins for stores and external actions. Run C still
needs to exercise the bridge case in its disposable guest.

### Child windows

The WK host asks the main process for a decision and reserves a window
ID on approval. The host checks the receipt, the opener and both the
requested and effective partitions before creating a view. The engine
gets its original open request with the session scripts followed by the
window preload. Only a successful creation announces a child to the
main process. The child uses the accepted preferences and joins the
window registry without a second creation request.

The supported popup option overrides are show, width, height and title.
Web preferences are checked separately. The WebKit1 test host retains
its external-browser path. Actual WebKit child navigation, opener
visibility and the first preload message remain UNVERIFIED in Run C.

### Run C preparation and popup evidence

The WebKit1 wrapper runs as the fresh Aqua user. Only the preparation
result crosses from the SSH account. Each early loader refusal gets 15
seconds. A valid launch still gets 60. The successful path budgets
4,370 seconds plus setup within 4,500. Guest timing is UNVERIFIED.

For the partition check, the same-partition control must create a child
of the expected class. A reported refusal fails if the host created
another child. A report that the second child read nothing needs both
creations in the expected class.

For the positive popup checks, the fixture records the result of opening
the child before asking for its page. A reported null or exception can
therefore prove failure even when reading the missing page then errors.
This requires the matching launch, opener and fixture answer. It can
never establish a pass. A timeout or crash leaves the check incomplete.

Local checks used Python 2.7 and 3 in electron/tests/stage2. Running
`python -B -m unittest test_final_cells test_final_fixtures` with each
interpreter passed 24 checks including both recorded versions. These
checks use synthetic observations. Converted guest results are pending.

### Run C HTTPS control

Only the test core in the disposable guest may install the certificate
handler. The driver captures the exact temporary leaf before launching
`browser-window-insecure-content`. The fresh user, guest marker and
fixture argument are required. The fixture chooses an ephemeral port.
The handler accepts only a direct HTTPS server trust challenge on
`127.0.0.1` with the captured leaf. It cancels other challenges.
Missing match evidence or any mismatch makes the control incomplete.
This measures mixed content. The session certificate API remains
unverified and the test installs no certificate in a trust store.

On 10.9.5, a local windowless SDK 10.11 harness used the same handler
on its own delegate with a temporary Python server on IPv4 loopback.
In the local experiment, `sh compile-pin.sh` and `python3 -Bu test-pin.py`
reported `match served 3279 secure True`. Both a different certificate
for the same IP and the original certificate at `localhost.` yielded
`guest certificate mismatch`, error −999 and `NO PAGE`. This checks
the challenge handler only. The converted app and its separate
non-loopback HTTP control remain UNVERIFIED.

`sh tests/electron/core-build.sh` passed 18 tests including rejection
outside the fresh guest and checked the production core for test names.
The strict Objective-C compatibility check remains separate.

### Run C first dispatch

[Run 52411638153](https://github.com/Mavergreen/recaulk/actions/runs/52411638153/job/162125072309)
at `b1c2769` stopped on Linux before the guest. The version check and
library builds passed. In the build job log, `grep -c 'PASS tests/' LOG`
gave 199. The only line matching `FAIL tests/` named
`tests/no-crash-reports.sh`. The runner reported 200 host-independent
suites. No Run C guest observations were made.

Locally, `sh tests/no-crash-reports.sh` reproduced the failure in
`wk_bridge.m`. Its main saved the executable path before installing
the fault handlers. Moving that assignment after `leaveNoCrashReport()`
gave `no-crash-reports OK` with the same check. The probe build's CMake
configuration with `--build BUILD --target wk_bridge` produced
`Built target wk_bridge`. The guest paste cases have yet to run.

### Run C corrected dispatch

[Run 52431579588](https://github.com/Mavergreen/recaulk/actions/runs/52431579588/job/162192602442)
at `15f55dd` included only the startup reorder over `b1c2769`.
In the Linux build log, `grep -c 'PASS tests/' LOG` gave 200, including
`tests/no-crash-reports.sh`. The log reported `stage2-build OK` and
`probes-build OK`, then `probes-verify FAILED`. The script argument
check in `electron/tests/stage2/test_verify.py` reported
`'webviewTag' : private`. The guest, publication and retry were skipped.

Locally, `python3 -B -m unittest electron.tests.stage2.test_verify.ProgramsTest`
reproduced the missing argument. The facts probe now passes Boolean
false explicitly. The private script only watches for webviews when
that argument is strictly true. With `GUEST_PYTHON` set to each of
`/usr/bin/python2.7` and `python3`, running
`python3 -B -m unittest electron.tests.stage2.test_verify` passed all
36 tests. Both `sh tests/electron/stage2-build.sh` and
`sh tests/no-crash-reports.sh` passed. Run C guest results remain
UNVERIFIED.

### Run C with explicit webviewTag

[Run 52452042988](https://github.com/Mavergreen/recaulk/actions/runs/52452042988/job/162261264846)
at `973176c` passed all 200 host-independent suites and the probe
verifier. The Linux job log gave 200 for `grep -c 'PASS tests/' LOG`,
`probes-verify OK: 592 tests` and 25 successful test groups for
`grep -c ': Ran .*test' LOG` in the C acceptance step. The sanitizer
control failed separately. The out-of-bounds read in the test program
at `accept_cli.c:390` reported insufficient space and exited 1 before
the expected AddressSanitizer heap diagnostic. Mavericks was skipped.

A local Debian container with GCC 14.2 reproduced the diagnostic on the
isolated control with `cc -fsanitize=address,undefined -fno-sanitize-recover=all -std=c11 -g -O1 control.c -pthread -o control` then
`./control --read-past`. Making the pointer itself volatile produced
`AddressSanitizer: heap-buffer-overflow` for the same one-byte read.
Running the control portion of `tests/electron/accept-c.sh` with the
full test executable confirmed that diagnostic on Linux and status
70 under Guard Malloc on Mavericks. The 25 groups were not rerun
locally for this change.

### Run C with the sanitizer control fix

[Run 52460838128](https://github.com/Mavergreen/recaulk/actions/runs/52460838128/job/162293000198)
at `dc4dca4` passed 200 host-independent suites, 592 probe tests, C
acceptance including the sanitizer control, and the 17 loader observation
tests. In the Linux build log, `grep -E 'probes-verify OK|accept-c OK|EHImage.c:169' LOG`
also shows where the Node facts check stopped. GCC rejected the empty
translation unit in `EHImage.c` under `-Werror=pedantic`. The guest
did not start.

The native reader portion of `sh tests/electron/node-facts.sh` in a
network-isolated Debian container with GCC 14.2 reproduced the error.
Compiling just the portable sources there passed all 60 reader checks
using the pinned Node package's embedding.json. The Apple builds
still include EHImage.c. On Mavericks the full script reported
`node-facts OK (77 checks)`. The Linux cross-build with this change
remains UNVERIFIED.

### Run C with the portable Node reader

[Run 52489284470](https://github.com/Mavergreen/recaulk/actions/runs/52489284470/job/162383914988)
at `8b13741` passed the Linux Node reader and cross-build. In the build
log, `grep -E 'node-facts OK|probes-verify OK|accept-c OK|sdk-declarations-source OK' LOG`
gave 62 Node checks, 592 verifier tests and both other checks OK.
The build stopped at release notes. The snapshot's copy of
`electron-interface-agreed` had 31 words where the limit was 30.
Mavericks was skipped.

In a temporary copy, `sh tests/release-notes-sentences.sh` from
`d290e27` reproduced the failure. Using that commit's sentence gave
`release-notes-sentences OK`. With a stand-in archive containing the
expected top directory, the workflow's `release-notes.sh` command wrote
`dist/RELEASE_NOTES.md` for 20261228.1. That check covers local note
generation only.

### First Run C guest results

[Run 52497599964](https://github.com/Mavergreen/recaulk/actions/runs/52497599964)
on `a5a6da7` passed the Linux build, fixture comparison and macOS tier.
The snapshot used the release-note sentence from `d290e27`. Linux job
162413297852 reported 200 host-independent suites, 592 probe tests,
`accept-c OK`, 62 Node checks and successful release-note generation.
The [fresh-user job](https://github.com/Mavergreen/recaulk/actions/runs/52497599964/job/162428840819)
failed. Publication and retry were skipped.

Replaying `python3 -B electron/tests/stage2/verify_final.py LOG` on
the unwrapped job log gave `stage2-final: FAIL`. The fresh user and
network filter passed. So did the loader, bad receipts, mixed-content
setting, both cross-app directions, relaunch, compatibility bump,
named stores through the engine and converted apps, page process
death, history restoration and the closed-view check. Keychain
isolation remains blocked on signing.

Both window-open classes passed for both Electron versions. All six
browser-window comparisons were incomplete. Calling `verify_final.read`
on the same log gave complete fragments and no duplicates. Counting
`final_cells.fixture` results with the same references, adjusted inputs
and differences as `final_cells.judge` gave the following breakdown.
Absent rows count as missing here and make their cell incomplete.

| Electron | Passed | Incomplete controls | Missing | Total |
| --- | ---: | ---: | ---: | ---: |
| 28.3.3 | 34 | 3 | 5 | 42 |
| 44.12.2 | 35 | 3 | 4 | 42 |

- All six permission controls recorded `silent` and handler asked
  `false`. All six insecure-content launches exited 124 with no answer.
  The log cannot locate the timeout. The separate plist check passed.
- `grep 'fixture unavailable' LOG` also showed three directory-not-empty
  errors during cleanup. These affected 28 A1 closed-document, 28 A3
  page-prompt and 44 A1 cross-origin. No verdict follows for those rows.
- `grep 'CASE .* FAIL' LOG` showed WebKit1 waiting ten seconds for
  a cookie change in both timing modes. The WK scheme test got
  `application/octet-stream` for answer.css where it expected `text/css`.
  Both paste children failed the document focus check. File-page fetch
  remained a reported partial case.
- The WebKit1 baseline reported `ERR_FAILED (-2) loading 'about:blank'`
  before hitting its 900-second timeout. The guest judge reported
  `webkit1-suites: INCOMPLETE timeout`. The 241-check baseline is open.

These results do not qualify any new production class for enforcement.

### Local follow-up to Run C 52497599964

- `python -B -m unittest` with the eight Stage 2 acceptance modules
  passed 90 tests each on Python 2.7 and 3. Simulated Errno 66 at a child
  and the root originally discarded a valid result. Cleanup now retries
  three times at most. A permanent error still fails the row. Replaying
  `verify_final.py LOG` returned 1 and `cmp` found the original verdict
  unchanged.
- `grep -A4 'wk_scheme_answers: engine_wk.m' LOG` showed answer.css
  returning `application/octet-stream`. A local Objective-C harness
  (`sh "$W/css-check.sh"`, W is the private Stage 2 evidence directory)
  compiled EHWKSchemes.m with the system type lookup returning NULL.
  Both CSS spellings changed from octet-stream to text/css. The unknown
  extension stayed octet-stream. `sh tests/electron/core-build.sh`
  passed 18 checks. Explicit response overrides await guest verification.
- `sh "$W/trace-load.sh"` instrumented the WebKit1 policy listener and
  provisional start on a fresh view. On immediate approval, the listener
  returned before the provisional start, which still carried key 1.
  The host had already cancelled it and saw `fail 1, start 0, commit 0,
  finish 0`. With deferred answers the start preceded even the refusal.
  The host saw `start 2, commit 0, finish 2` for that refused blank.
  The local fix asks the host before submitting a numbered initial
  `about:blank` and consumes that approval once for the matching request.
  Whether this resolves the full baseline timeout remains UNVERIFIED.
- `sh "$W/check-broader.sh"` ran five windowless WebKit1 cases with
  immediate and deferred replies. Load numbers, single endings,
  replacement at start, initial blanks and the cookie stand-in all
  passed twice. The local harness used a temporary Python loopback
  server for the silent endpoint as well. Stopping before a deferred
  question initially produced one stale question. The fixed case
  requires zero. A held answer after stop, replacement or close
  cannot start the old load.
- The stand-in reported the test cookie absent before the write and
  matching both after set and at completion. Guest Foundation storage
  remains UNVERIFIED. The paste tests now wait for document focus and
  recheck the native responder. Both built. Real paste remains guest-only.
- `sh tests/electron/core-build.sh` initially showed no phase messages
  for a windowless test page. All 19 checks passed after adding test
  core diagnostics. Only the permission and insecure-content fixture
  names select them. The check uses a synthetic page function, exercises
  both names, rejects ambiguous selectors and checks the messages stay
  on stderr. The production binary check excludes the phase marker.
  Look for `fixture-phase` in the next guest log. A script, fetch or
  image marker names the expression submitted for evaluation. A result
  says it returned, with the fixture still responsible for its verdict.
  The leave marker separates window teardown. Real geolocation requests
  and mixed-content outcomes remain UNVERIFIED in this build.

### Run C proxy lifetime check

[Run 52782330839](https://github.com/Mavergreen/recaulk/actions/runs/52782330839)
at `cf42958` stopped before Mavericks. Linux job 163374522194 ran 200
host-independent suites. Only `tests/electron-worlds.sh` failed, in six
proxy lifetime cases. On Node 24.24.0 the unchanged suite passed locally.
Queuing 150 other finalizers before collection reproduced the six failures.
The scheduling of finalizers in that Linux job remains UNVERIFIED.

At `24d6926` the test checks the live proxy first, then yields between
collection attempts for up to three seconds after dropping it.
`sh tests/electron-worlds.sh` passed 306 tests. Three runs with the backlog
passed all six cases each time. Holding the proxy deliberately still failed
all six. The [next Linux job](https://github.com/Mavergreen/recaulk/actions/runs/52844626950/job/163586927073)
at `4625429` passed the suite in eight seconds, all 200 host-independent
suites, 596 verifier checks and C acceptance. This snapshot includes
the lifetime test change alone over `cf42958`.

### Run C 52844626950 on 2026-12-30

[The guest job](https://github.com/Mavergreen/recaulk/actions/runs/52844626950/job/163606003109)
ran the fresh-user probes on `4625429`. Linux, the fixture comparison
and the macOS tier passed. Replaying the job log with
`python3 -B electron/tests/probes/judge.py LOG` gave `fresh-user: PASS`,
`webkit1-suites: PASS` and `stage2-final: FAIL`. The WebKit1 comparison
retains its known failed-load exception.

`python3 -B electron/tests/stage2/verify_final.py LOG` now reported PASS
for both paste paths and both named-store checks. The menu and editing
command each returned the exact path. The converted app passed all five
launches, including the overlapping pair and the read after clearing.
The log showed `CASE wk wk_scheme_answers PASS`.
The loader, cross-app, named-store and four popup checks passed again.
The Keychain check remains blocked on signing. Counting as in the first
guest run, with the records from run 52160476272, gave these results.

| Electron | Passed | Incomplete permission control | Missing mixed-content answer | Total |
| --- | ---: | ---: | ---: | ---: |
| 28.3.3 | 36 | 3 | 3 | 42 |
| 44.12.2 | 36 | 3 | 3 | 42 |

- `grep 'fixture-phase ' LOG` showed twelve location requests from the
  page script and no geolocation delegate request. Each handler control
  recorded `silent` and `false`. In facts run 52170335420 the visible
  F12 denial control recorded `asked: true` and `denied`. The converted
  windows were hidden. The effect of visibility remains UNVERIFIED.
- All six HTTPS pages returned from script, fetch and image evaluation.
  Each plain page finished navigation and returned from the script and
  script-mark evaluations. Each then entered fetch with no result before
  exit 124. The URL used a non-loopback address. These observations do
  not identify the cause of the stall or qualify mixed content.
- `grep 'cookie probe' LOG` showed Foundation policy 2 and zero matches
  before, after and at completion of the write, in both timing modes.
  The stand-in matched after each write. Both WebKit1 round trips failed.
  The baseline session suite separately passed its cookie checks.

In the test harness, restoring Foundation's shared jar still left the
stand-ins for `setCookie:` and `deleteCookie:` installed. At `af85545`,
`sh tests/electron/outside.sh` printed `cookie guard OK` on 10.9.5.
The counter checked the jar, domain, calling thread and exception cleanup.
Only the disposable guest case may write its test cookies through to
Foundation. That path still needs a guest measurement.

### Dotted localhost in genuine Electron

[Run 52857217930](https://github.com/Mavergreen/recaulk/actions/runs/52857217930)
at `c0c2466` recorded answers from Electron 28.3.3 and 44.12.2
with visible permission windows and an HTTP target on `localhost.`.
Both versions reported 110 runs, none incomplete, three unexpected
differences and three undetected changes with protection disabled.
The fuse-off questions completed. Download the records with
`gh run download 52857217930 -R Mavergreen/recaulk`.

In the three browser-window classes on each version, both the protected
and the unprotected pages executed the script and read `open`. The
HTTP server saw `/insecure.js` and `/open` in both cases. This address
cannot distinguish the two on those Electron versions. All six visible
permission controls reported a call to the handler and error 1 on denial.
The two no-handler answers still differed from the runtime policy as
expected. These records were kept out of the acceptance references.

### P6 cookie readback on 2026-12-30

Two local windowless probes on 10.9.5 used SDK 10.11 and a fresh
nonpersistent store for each page. In the private P6 scratch directory,
`python3 -B jar.py` tested `eapp://bundle` and `eapp://bundle.test`.
`python3 -B matched.py` tested `eapp://127.0.0.1`. Both used HTTP on
127.0.0.1 as a control. Each tried a direct write and a write after
calling `pushState` and `history.back()`.

The probes set `document.cookie` to `stage2=kept` and read it immediately
and again after 1.5 seconds. They counted matching cookies through
`WKHTTPCookieStore`, inserted the same cookie natively, counted again
and read the page once more.

| Scheme | Both page reads | Native count before insertion | After insertion | Final page read |
| --- | --- | ---: | ---: | --- |
| eapp (six cases) | Empty | 0 | 1 | Empty |
| HTTP (four controls) | stage2=kept | 1 | 1 | stage2=kept |

All pages reported `navigator.cookieEnabled` as true. Neither the delay
nor native insertion restored page readback in these cases. P6 still
blocks scheme privileges.

Follow-up Option C probes on 10.9.5 (2026-12-31, Aqua WebKit, fresh
stores with `http://127.0.0.1` control) tested `Set-Cookie: hdr=1;
Path=/` response headers, `WKWebsiteDataStore.defaultDataStore`,
`NSHTTPCookieOriginURL`, `setCookiePolicy:Always`,
`_setCookieAcceptPolicy:Always`, `_setCookieEnabled:YES`, and
`_registerURLSchemeAsSecure:@"eapp"`. All left `eapp://bundle.test`
with `hdrJar=0`, `jsJar=0`, and `document.cookie=""` (even with
`isSecureContext=true` and `navigator.cookieEnabled=true`).
`WKHTTPCookieStore -getCookiesForURL:` returned `1` for
`eapp://bundle.test/a.html`, `http://bundle.test/a.html`, and
`https://bundle.test/a.html` after native insertion, while the page
still read `""`. `_setShouldRelaxThirdPartyCookieBlocking:` raised
`NSObjectNotAvailableException` (Safari-only). The `http://127.0.0.1`
control read `hdr=1; js=1; nat=1`. Thus WebKit's native cookie store
matches `eapp://`, while no public or inspected private
configuration selector enables `document.cookie` or `Set-Cookie` on
`eapp://` in this WebKit build.

### Run C 52879545770 on 2026-12-30

[The guest job](https://github.com/Mavergreen/recaulk/actions/runs/52879545770/job/163716668899)
ran commit `e4a8b7b`. Linux passed 200 host suites and 599 probe tests.
Replay with `python3 -B electron/tests/probes/judge.py LOG` and
`python3 -B electron/tests/stage2/verify_final.py LOG`. The fresh user
and WebKit1 baseline passed. Stage 2 was INCOMPLETE.

The cookie guard now let both Foundation timing modes read the written
cookie. Each printed `present=1 match=1` at completion. The engine
reported `CASE webkit1 cookies_round_trip PASS`. Both paste cases passed.

Against the records from 52860262319, the fixture counts were as follows.

| Electron | Passed | Incomplete permission control | Total |
| --- | ---: | ---: | ---: |
| 28.3.3 | 39 | 3 | 42 |
| 44.12.2 | 39 | 3 | 42 |

All six mixed-content cases passed with dotted localhost. Permission
controls returned `silent` and `false`. Counting lines in the guest log
with `grep -c` gave 12 for `fixture-phase where`, 12 for
`outside NSWindow makeKeyAndOrderFront:` and zero for
`fixture-phase geolocation-request`. The test core intercepted window
display even when the script asked to show the window. The effect of
actual visibility on permission requests remains UNVERIFIED.

Two other checks were incomplete.

- `UNIT wk_bridge PASS, 1 NOTRUN: file_page_fetches_a_file` includes the
  same partial result as 52844626950. The page's fetch returned
  `TypeError: Load failed` and XMLHttpRequest reported `refused`.
  The verifier requires all bridge cases to pass.
- The engine's named stores passed. The converted app's report was
  absent. Removing its scratch Library directory raised error 66
  (directory not empty). The five launch attempts alone cannot tell
  us whether their results would have passed.

Local regression tests at `3114a75` reproduced error 66 and checked
that cleanup retries leave the launch count unchanged. They also checked
that a second cleanup error preserves the launch error. In
`electron/tests/stage2`, `python3 -B -m unittest test_final_stores
test_final_fixtures test_final_loader test_verify_final` passed 65
checks, as did Python 2.7.

### Run C 52889579346 on 2026-12-30

[The guest job](https://github.com/Mavergreen/recaulk/actions/runs/52889579346/job/163756371821)
ran commit `bf9a6c5`, carrying the eight approved test files from
`3114a75` and `4d06016` over `e4a8b7b`. Linux passed 200 host-agnostic
suites, 603 probe verification tests, C acceptance, fixture comparison,
and conformance. The macOS tier passed. Replay with
`python3 -B electron/tests/probes/judge.py LOG` and
`python3 -B electron/tests/stage2/verify_final.py LOG`.

The fresh user, WebKit1 baseline, all 10 class/kind/version entries,
and `converted-named-stores` passed. Stage 2 remained INCOMPLETE.

| Electron | Passed | Incomplete | Total |
| --- | ---: | ---: | ---: |
| 28.3.3 | 42 | 0 | 42 |
| 44.12.2 | 42 | 0 | 42 |

All six permission cases now displayed both app windows inside the
disposable guest: `grep -c` gave 12 for `fixture-phase where`, 12 for
`fixture-phase geolocation-request`, 12 for
`fixture-phase permission-decision`, and 0 for
`outside NSWindow makeKeyAndOrderFront:` or `outside NSWindow orderFront:`.
Every permission control reported `the handler was asked` as `true` and
`a handler's refusal reaches the page` as `error 1`. Both no-handler
claims matched the expected values (`error 1` for geolocation and
`false` for notifications).

`converted-named-stores: PASS` completed all six phases (`seed`, `hold`,
`peer`, `overlap`, `clear`, `again`) with 5 identified launches and 0
occurrences of `Errno 66` or `Directory not empty`.

Two items remain non-PASS in `stage2-final`:

- `units: INCOMPLETE wk_bridge` (`CASE wk file_page_fetches_a_file
  NOTRUN partial: WebKit refuses what Electron allows by default`, F10).
- `cap:node-keychain: BLOCKED signing` until each converted app is
  signed separately.

### Maintainer decisions on 2026-12-31

- **F10 (`file_page_fetches_a_file`):** Accepted and documented as a
  `partial` WebKit compatibility difference (not reported as a pass;
  kept visible in `wk_bridge` output for apps relying on Electron's
  default `grantFileProtocolExtraPrivileges` behavior).
- **Direct `WKWebView` `paste:` and three `_close` calls:** Approved
  as deviations for `drydock-objc` strict checking. `cap:node-keychain`
  remains `BLOCKED signing` until Drydock signs each app separately.

See `tests/electron/aqua-webkit-needs.md` for the full list of Aqua
WebKit upstream needs, current deviations, and removal triggers.

### Task 17 custom-scheme privilege matrix on 2026-12-31

Following Option 2 approval for AWK-01 (P6), two local 10.9.5 probes
tested `eapp://bundle` with `setURLSchemeHandler:forURLScheme:` both
with and without `_registerURLSchemeAsSecure:@"eapp"`, plus an
`http://127.0.0.1` foreign-origin page and a second store with no
handler.

| Condition | `origin` | `isSecureContext` | `pushState` | `fetch` | `localStorage` | `indexedDB` | `crypto.subtle` | `serviceWorker` | Foreign fetch (no CORS) | Cross-session |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Without `_registerURLSchemeAsSecure:` | `eapp://bundle` | `true` | `/pushed` | `ok` | `v` | `v` | `ok` | `object` | `BLOCKED` | empty |
| With `_registerURLSchemeAsSecure:` | `eapp://bundle` | `true` | `/pushed` | `ok` | `v` | `v` | `ok` | `object` | `BLOCKED` | empty |

CORS probes between `eapp://bundle` and `http://127.0.0.1` enforced
headers both ways: with `Access-Control-Allow-Origin: *`, both
`eapp -> http` (`HTTP-CORS-OK`) and `http -> eapp` (`CORS-OK`) passed;
without the header, both were `BLOCKED`. A simple Python WebSocket
upgrade handler returned `err` (UNVERIFIED against a full WebSocket
server; Run B `52170335420` already measured P6 loopback WebSocket).

Because Aqua WebKit grants `secure`, `fetch`, `pushState`, storage,
`crypto.subtle`, and CORS even without `_registerURLSchemeAsSecure:`
(AWK-19), Task 17 may only admit whole privilege items that already
include those capabilities, never `none` or `standard` alone. A
follow-up 10.9.5 probe tested `navigator.serviceWorker.register('/sw.js')`:
`eapp://bundle` rejected with `TypeError: serviceWorker.register() must
be called with a script URL whose protocol is either HTTP or HTTPS`
(AWK-20), while the `http://127.0.0.1` control registered cleanly.
`document.cookie` / `Set-Cookie` remains `partial` (AWK-01).

### Task 8B IPC backpressure measurements on 2026-12-31

On macOS 10.9.5, a default `AF_UNIX` `SOCK_STREAM` `socketpair` has
`SO_SNDBUF = 8192` and `SO_RCVBUF = 8192`. Before `db8e42b`, sending a
64 KiB `window.send` followed immediately by `callSync('window.state')`
in `channel.js` stalled even against an immediate 0 ms reader (`1502 ms`
wall, `1505 ms` CPU, `65658` bytes stuck in `socket.writableLength`).

After `db8e42b` (`channel.js` FIFO `outQueue` via direct `fs.writeSync` +
`Atomics.wait`, `EHChannel.m` `poll()` on `EAGAIN` with atomic `_running`
and `offset == 0` truncation guard) and `f1c6bd8` (event-driven window
lifecycle state eliminating `callSync('window.state')` polling), a
1 MiB `window.send` followed by `callSync` against a 100 ms paused
reader completed identically across all socket buffer sizes:

| Buffer setting | Actual `SNDBUF`/`RCVBUF` | Drained | Order | Wall | CPU | Pending |
| --- | --- | --- | --- | --- | --- | --- |
| Small 4 KiB | `4096` / `4096` | `1048714` B | `[1, 2]` | `339 ms` | `41 ms` | `0` |
| Default 8 KiB | `8192` / `8192` | `1048714` B | `[1, 2]` | `255 ms` | `28 ms` | `0` |
| Enlarged 256 KiB | `262144` / `262144` | `1048714` B | `[1, 2]` | `113 ms` | `14 ms` | `0` |

`EHChildMainProcess.m` raises both ends of its `AF_UNIX` `socketpair` to
256 KiB best-effort while correctness holds at any buffer size. Converted
app fixture verification under Drydock piece 6 remains separate.
