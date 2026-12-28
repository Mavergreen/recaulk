#!/usr/bin/env python3
# platform: host-agnostic -- python3 off the guest; python 2.7 in it, where judge.py runs it too
# spec: tests/electron/probes-verify.sh -- turns a run's ELECTRON-PROBE lines into verdicts, failing closed:
#       a mode or check that did not report, or a negative whose positive control did not hold, never passes
"""usage: verify.py LOG [--rules RULES | --unfinished]

LOG is a job log holding one run: the guest's lane line, one line per mode, the server's line, one baseline line
for each run of the upstream suites and the lane-suites line after them. A log without the baseline's five lines
and the lane-suites line is never PASS: stage 0 passes only with the upstream suites measured in the same run.
A log of a stage-1 lane (electron/tests/probes/selection.py) also holds lines of mode stage1. Its verdict is printed as "stage1:
...", apart from stage0's, and the exit status is 0 only when both pass.
RULES is a Python file whose RULES replaces the table here.
Prints one verdict per mode (baseline's with the checks it classifies, one indented line each) and then
"stage0: PASS|FAIL|INCOMPLETE"; exit 0 only on PASS.
--unfinished judges no check: it prints "MODE: REASON" for each mode that did not finish, and exits 1 if any did
not (tests/electron/probes-build.sh, on a 10.9 host where the verdicts cannot all pass).
"""
import argparse
import collections
import io
import json
import os
import re
import sys

MARK = "ELECTRON-PROBE "


def aqua_webkit_version(here=os.path.dirname(os.path.abspath(__file__))):
    """components/aquawebkit/version's VERSION: beside this file where build-electron-probes.sh copies it, else in
    the checkout. None when neither holds one, so that pinned_webkit fails closed; the guest imports this file only
    for RULES."""
    for path in (os.path.join(here, "aquawebkit-version"),
                 os.path.join(here, os.pardir, os.pardir, os.pardir, "components", "aquawebkit", "version")):
        if os.path.isfile(path):
            with open(path) as pin:
                for line in pin:
                    if line.startswith("VERSION="):
                        return line[len("VERSION="):].strip() or None
    return None


def mapped_current_version(version):
    """LC_ID_DYLIB's current_version holds three parts (16.8.8 bits), and WebKit writes there its CFBundleVersion's
    first three without the leading platform digit 9: llvm-otool -L of the installed 9625.2.8.11.9.3 on the
    maintainer's 10.9 box says 625.2.8 beside that plist (2026-12-25). In the guest, run 51791824941 reported the
    same for 9625.2.8.11.9.3, and runs 1 to 4 for 9625.2.8.11.9.1.
    Measured for those two only; for another VERSION this rule is UNVERIFIED until a probes run reports it. It
    cannot tell .3 from another 625.2.8 build, which the plist does; a stale stock image would differ here, under a
    new plist."""
    parts = version.split(".") if version else []
    if len(parts) < 3 or not parts[0].startswith("9") or len(parts[0]) < 2:
        return None
    return ".".join([parts[0][1:]] + parts[1:3])


AQUA_WEBKIT = aqua_webkit_version()
AQUA_WEBKIT_MAPPED = mapped_current_version(AQUA_WEBKIT)

WEBCONTENT = "/com.apple.WebKit.WebContent.xpc/"
# where every run's renderer was: run 51660081497's session line, and the same in runs 2 to 4
WEBKIT_FRAMEWORK = "/System/Library/Frameworks/WebKit.framework/"


def webcontent(path):
    """The WebContent executable of the system's WebKit, and no other copy of one."""
    return isinstance(path, str) and path.startswith(WEBKIT_FRAMEWORK) and WEBCONTENT in path


def pinned_webkit(value):
    return (AQUA_WEBKIT is not None and AQUA_WEBKIT_MAPPED is not None and value["path"].startswith(WEBKIT_FRAMEWORK)
            and value["mapped_current_version"] == AQUA_WEBKIT_MAPPED and value["version"] == AQUA_WEBKIT)


def true(value):
    return value is True


def fields(**expected):
    """A predicate: the value is an object with exactly these fields, each equal to (and typed as) expected."""
    def held(value):
        return sorted(value) == sorted(expected) and all(
            type(value[name]) is type(want) and value[name] == want for name, want in expected.items())
    return held


def undefined(value):
    return value == "undefined"


def refused(value):
    """A cross-origin frame's messages arrived, carried its own origin, and none was accepted."""
    return (sorted(value) == ["accepted", "origin_is_b", "refused"] and value["refused"] >= 1
            and value["accepted"] == 0 and value["origin_is_b"] is True)


def stubs_installed(value):
    """Installed by the page-world user script at document start. The host's evaluate ("inFrame", "mainFrame")
    is the recorded fallback where the page world takes no user script; it fails here, as nothing then puts the
    install before the page's first script. The order the preload saw is recorded, not judged."""
    return (sorted(value) == ["installed", "order", "via"] and value["installed"] is True
            and value["via"] == "userScript" and isinstance(value["order"], list)
            and all(isinstance(step, str) for step in value["order"]))


def five(value):
    return type(value) is int and value == 5


def busy_answered(value):
    """The host answered after spinning its run loop 200 ms, and the page waited for it."""
    return (sorted(value) == ["answered", "host_spun_ms", "page_waited_ms"] and value["answered"] is True
            and all(type(value[k]) is int and value[k] >= 200 for k in ("host_spun_ms", "page_waited_ms")))


def reentrant(value):
    """The host held the call and answered it with what a round-trip it began on the call's arrival brought back,
    so no value that arrived before the call can pass."""
    return fields(completed=True, used_round_trip_value=True, held=True, round_trip_during=True)(value)


def at_least_64_kib(value):
    """The largest payload of 1 KiB, 64 KiB, 1 MiB and 8 MiB that round-trips; 64 KiB is enough for stage 0."""
    return type(value) is int and value >= 65536


def inventory(predicate):
    """Marks a check that is measured for the inventory: where it does not hold, or its positive control does not,
    the mode's verdict records it unavailable instead of failing. Unreported, or reported with no control where one
    is needed, it is incomplete like any other."""
    def held(value):
        return predicate(value)
    held.inventory = True
    # what the predicate rests on still holds the check incomplete
    for kept in ("premise", "unexplained"):
        if hasattr(predicate, kept):
            setattr(held, kept, getattr(predicate, kept))
    return held


def named_works(value):
    """A store made from _WKWebsiteDataStoreConfiguration kept what was written, for a second view and after a
    relaunch, under its own directory. "spi" lists the SPI selectors the mode sent; it is recorded, not judged."""
    return (sorted(value) == ["configuration_class", "on_disk", "relaunch", "second_view", "spi", "store"]
            and all(value[k] is True for k in ("configuration_class", "on_disk", "relaunch", "second_view", "store"))
            and isinstance(value["spi"], list))


PROBE_BUNDLES = ("dev.mavergreen.recaulk.probe.a", "dev.mavergreen.recaulk.probe.b")


def apart_by_app(value):
    """Bundle B's default store saw none of what bundle A wrote. "paths" records where WebKit kept it."""
    return (sorted(value) == ["bundle_a", "bundle_b", "cookie", "indexed_db", "local_storage", "paths"]
            and (value["bundle_a"], value["bundle_b"]) == PROBE_BUNDLES
            and all(value[k] == "absent" for k in ("cookie", "local_storage", "indexed_db")))


def a_was_on_disk(value):
    """B's "absent" counts only if what it did not see was there to be seen: before B ran, files under ~/Library
    held bundle A's nonce in a cookie jar, in bundle A's localStorage and in its IndexedDB. The control, A reading
    its data after B, shows only that it reached disk at some time."""
    paths = value.get("paths")
    holding = paths.get("a_holding") if isinstance(paths, dict) else None
    if not isinstance(holding, list):
        return False
    own = [path for path in holding if "/%s/" % PROBE_BUNDLES[0] in path]
    return (any(path.endswith(".binarycookies") for path in holding)
            and any("/LocalStorage/" in path for path in own) and any("/IndexedDB/" in path for path in own))


NOT_ON_DISK = "bundle A's data was not on disk before B ran"
apart_by_app.premise = (a_was_on_disk, NOT_ON_DISK)


def b_saw_it(value):
    return any(value.get(item) == "present" for item in ("cookie", "local_storage", "indexed_db"))


def store_apart(value):
    """Bundle B's own store saw none of what bundle A wrote to its own. "cookie_jar" says which jar held A's cookie
    before B ran and "b_own" what B then read back of its own write, both judged by own_unexplained; "own" (what A's
    own store's paths hold), "paths" and "spi" are recorded, not judged."""
    return (sorted(value) == ["available", "b_own", "bundle_a", "bundle_b", "cookie", "cookie_jar", "indexed_db",
                              "local_storage", "own", "paths", "spi"]
            and value["available"] is True and (value["bundle_a"], value["bundle_b"]) == PROBE_BUNDLES
            and all(value[k] == "absent" for k in ("cookie", "local_storage", "indexed_db"))
            and value["cookie_jar"] in ("shared", "own", "other", "none") and isinstance(value["spi"], list))


def own_unexplained(value):
    """Why B seeing nothing would show nothing, or None. A's cookie has to have been in A's own store's jar: B reads
    the shared one, so a cookie there that B did not see is unexplained. Before B ran, files under A's own store
    held A's nonce in that jar, localStorage and IndexedDB. B's store then has to read back what B writes to it: in
    the same view, so that shows B's store answers, not that what it holds reaches the disk (UNVERIFIED)."""
    jar = value.get("cookie_jar")
    if jar == "shared":
        return "A's cookie was in the jar every app shares, so B not seeing it is unexplained"
    if jar == "other":
        return "A's cookie was in a jar that is neither its own store's nor the shared one"
    paths, own = value.get("paths"), value.get("own")
    holding = paths.get("a_holding_before") if isinstance(paths, dict) else None
    if jar != "own" or not own or not isinstance(holding, list):
        return NOT_ON_DISK
    mine = [path for path in holding if own.lower() in path.lower()]
    if not (any(path.endswith(".binarycookies") for path in mine)
            and any("/LocalStorage/" in path for path in mine) and any("/IndexedDB/" in path for path in mine)):
        return NOT_ON_DISK
    b_own = value.get("b_own")
    if not isinstance(b_own, dict) or [b_own.get(k) for k in ("cookie", "local_storage", "indexed_db")] != ["present"] * 3:
        return "bundle B's store did not read back its own data"
    return None


# what B saw is a leak whatever else did not hold, and fails before the control or the premise is asked about
store_apart.leak = b_saw_it
store_apart.unexplained = own_unexplained


def identified_apart(value):
    return store_apart(value)


identified_apart.leak, identified_apart.unexplained = store_apart.leak, store_apart.unexplained
# the one report that is recorded unavailable: this WebKit has no +[WKWebsiteDataStore dataStoreForIdentifier:]
identified_apart.unavailable = lambda value: sorted(value) == ["available", "spi"] and value["available"] is False


def renderers(value):
    """The WebContent PID of each view; whether stores shared one is recorded, not judged."""
    return (sorted(value) == ["pids", "shared"] and isinstance(value["shared"], bool) and len(value["pids"]) >= 2
            and all(type(pid) is int and pid > 0 for pid in value["pids"].values()))


def popup(value):
    """WebKit asked the UI delegate, and nil from it denied the popup. Whether the configuration it passed had the
    opener's data store is recorded, not judged."""
    return (sorted(value) == ["asked", "data_store_is_openers", "denied"] and value["asked"] is True
            and value["denied"] is True and isinstance(value["data_store_is_openers"], bool))


def denied(*paths):
    """sandbox_check's answer for each of PATHS was "denied". An "allowed" among them fails; "absent" or "error"
    is no answer, so the check is incomplete."""
    def held(value):
        return (sorted(value) == sorted(paths)
                and all(answer in ("denied", "absent", "error") for answer in value.values()))
    held.premise = (lambda value: all(answer == "denied" for answer in value.values()),
                    "a file was not there to be asked about, or sandbox_check failed")
    return held


def outbound(value):
    """Recorded, not judged: WebContent may leave the network to the NetworkProcess (UNVERIFIED: no run measured
    which process makes WebContent's connections)."""
    return value in ("allowed", "denied", "error")


def profile(value):
    """What WebContent's bundle says about its sandbox, and which keychain file file_read_home_denied asked
    about; recorded, not judged."""
    return (sorted(value) == ["entitlements", "info_plist", "keychain", "renderer", "sb_files"]
            and webcontent(value["renderer"]) and isinstance(value["sb_files"], list)
            and sorted(value["keychain"]) == ["path", "source"]
            and value["keychain"]["source"] in ("login", "found", "created"))


class Candidates(object):
    """A mode with candidate mechanisms: it passes when one candidate passes every one of its checks, each named
    CANDIDATE_CHECK, and its verdict records every candidate's."""
    def __init__(self, *candidates):
        self.candidates = collections.OrderedDict(candidates)

    def names(self):
        return [name for rules in self.candidates.values() for name, _, _ in rules]


def sync_candidate(name, blocks, page_refused, frames):
    """The checks Task 5 names for one sync-path candidate; the three negatives carry their positive controls."""
    return (name, [
        (name + "_available", true, False),
        (name + "_blocks", blocks, False),
        (name + "_host_answers_while_busy", busy_answered, False),
        (name + "_reentrant", reentrant, False),
        # control: the same call with the token, which _blocks makes
        (name + "_page_refused", page_refused, True),
        # control: the page's own scan and hooks find decoys it planted in each place
        (name + "_token_unreadable", fields(**{"global": False, "dom": False, "cookie": False, "storage": False,
                                               "hooks": False, "performance": False}), True),
        # control: the new document's own token is accepted
        (name + "_stale_token_refused", fields(stale="refused", rotated=True), True),
        # control: the frame's call with its own token is accepted, so the replay's refusal is the token's doing
        (name + "_frames_separate", frames, True),
        (name + "_payload_limit", at_least_64_kib, False),
    ])


REFUSED_TRIES = dict(none="refused", guessed="refused", early_none="refused", early_guessed="refused",
                     page_got_answer=False)


# RULES = {mode: [(check, predicate, needs_control)] or Candidates}; a mode wkprobe accepts has a key here, and no other
# (tests/electron/probes-build.sh). The order is the order guest-run.sh runs them in: a mode after session
# counts only if session passed. Ordered for the guest's Python 2.7, too.
RULES = collections.OrderedDict([
    ("selftest", [("alive", true, False)]),
    ("session", [
        ("aqua", lambda value: value == "Aqua", False),
        ("appkit_visible", true, False),
        ("webkit_version", pinned_webkit, False),
        ("wkwebview_class", true, False),
        ("page_loaded", true, False),
        ("renderer", webcontent, False),
        ("restart_needed", lambda value: value is False, False),
    ]),
    # spec: probe.m "bridge-world" -- what each value holds; every negative carries its positive control
    ("bridge-world", [
        ("isolated_world_exists", fields(**{"class": True, "worldWithName": True, "replyHandlerInWorld": True,
                                            "userScriptInWorld": True}), False),
        ("preload_posts", fields(world_is_preload=True, from_origin_a=True, main_frame=True,
                                 reply_received=True), False),
        ("page_cannot_post", undefined, True),
        ("page_cannot_see_preload_globals", undefined, True),
        ("subframe_not_injected", undefined, True),
        ("cross_origin_frame_refused", refused, True),
        ("prototype_tamper_isolated", fields(polluted_seen=False, stringify_intact=True), True),
        # a fact the contextBridge probe relies on; this mode does not send the selector
        ("evaluate_in_frame_present", true, False),
    ]),
    # spec: probe.m "context-bridge" -- what each value holds; every negative carries its positive control
    ("context-bridge", [
        ("isolated_world_exists", fields(**{"class": True, "worldWithName": True, "replyHandlerInWorld": True,
                                            "userScriptInWorld": True}), False),
        ("stubs_installed", stubs_installed, False),
        # the page's first inline script calls window.api.add(2, 3) at top level
        ("before_page_scripts", five, False),
        # control: the same attacker forges against a late install, in a second view of the same run
        ("early_tamper_refused", fields(node_captured=False, forged_calls=0), True),
        ("sync_return", five, False),
        # spec: Electron docs/api/context-bridge.md -- "all other values are copied and frozen"; Date and
        #       ArrayBuffer are among the cloneable types; thrown Errors are copied; nested Objects and Arrays
        #       copy their values. "preload/page": what the preload saw, then what came back to the page.
        ("copy_semantics", fields(object_copied=True, frozen=True, date="Date/Date", error="Error/Error",
                                  array_buffer="ArrayBuffer/ArrayBuffer", nested="equal/equal", thrown="Error"),
         False),
        ("functions_both_ways", fields(callback_received=True, callback_result_returned=True,
                                       returned_function_works=True), False),
        ("promises_both_ways", fields(preload_to_page=True, page_to_preload=True), False),
        ("no_forge", fields(forged_calls=0, handle_found=False), True),
        ("no_observe", fields(mutations=0, events=0), True),
        ("tamper_isolated", fields(sync_return=5, hooks_during_call=0, preload_polluted=False), True),
    ]),
    # spec: probe.m "sync-path" -- what each value holds. A URL scheme task carries no WKFrameInfo, so the scheme
    #       candidate records frame_info false and is attributed by its token alone; the prompt one must agree
    #       with the frame WebKit names. Either fails if the iframe's replay of the main frame's token is accepted:
    #       the brief's "never the main frame's".
    ("sync-path", Candidates(
        sync_candidate("scheme", fields(answer=True, timer_fired_during=False), fields(**REFUSED_TRIES),
                       fields(attributed="iframe", frame_info=False, frame_is_main=None, replay="refused")),
        sync_candidate("prompt", fields(answer=True, timer_fired_during=False, panel_shown=False),
                       fields(panel_shown=False, **REFUSED_TRIES),
                       fields(attributed="iframe", frame_info=True, frame_is_main=False, replay="refused")),
    )),
    # spec: probe.m "storage" -- what each value holds; every negative carries its positive control
    ("storage", [
        # control: a second view on the same store reads both
        ("memory_partitions_isolated", fields(cookie="absent", local_storage="absent"), True),
        ("persistent_named_available", inventory(named_works), False),
        # control: the same named store reads all three in a second view, and again after a relaunch
        ("persistent_named_isolated",
         inventory(fields(cookie="absent", local_storage="absent", indexed_db="absent")), True),
        # control: bundle A reads all three of its own on relaunch. Recorded for the inventory: runs 2 to 4 measured
        #          B reading A's cookie through the shared ~/Library/Cookies jar, and the runtime keeps each app's
        #          data in +[WKWebsiteDataStore dataStoreForIdentifier:] instead (maintainer, 2026-12-25), which
        #          storage-identified judges
        ("default_store_per_app", inventory(apart_by_app), True),
        ("renderer_per_partition", renderers, False),
        # control: a view from the delegate allows the popup
        ("popup_configuration", popup, True),
    ]),
    # spec: probe.m "storage-named" and "storage-identified" -- the two alternatives to the default store, each
    #       with a nonce, a cookie name and processes of its own. control: bundle A reads all three on relaunch
    ("storage-named", [("named_store_per_app", store_apart, True)]),
    ("storage-identified", [("identified_store_per_app", identified_apart, True)]),
    # spec: probe.m "sandbox" -- what each value holds; every negative carries its positive control
    ("sandbox", [
        # control: the probe's own process answers unsandboxed
        ("sandboxed", true, True),
        # control, for this and the two like it: sandbox_check allows the probe's own process what it denies
        #          WebContent, and allows WebContent to read a file it has to
        ("file_read_home_denied", denied("keychain", "home_file"), True),
        ("file_write_denied", denied("home", "tmp"), True),
        ("network_outbound", outbound, False),
        ("process_exec_denied", denied("bin_sh"), True),
        ("profile", profile, False),
    ]),
])

# lines that are records about the run, not a probe mode's report
NOT_MODES = ("lane", "server", "baseline", "lane-suites", "lane-panes", "lane-node", "stage1")

# spec: electron/tests/baseline/guest-baseline.sh -- how many times it runs the upstream suites
BASELINE_RUNS = 5
# spec: tests/electron/check-suite.sh -- the one check a complete report may hold beyond those it always does
THREW = "the suite ran to the end"

# guest.pf's two passes, as `pfctl -vvs rules` prints them; its `set skip on lo0` is not a rule
SSH_PASSES = (
    re.compile(r"^pass in quick inet proto tcp from any to any port = (22|ssh)( flags \S+)? no state$"),
    re.compile(r"^pass out quick inet proto tcp from any port = (22|ssh) to any( flags \S+)? no state$"),
)


def ascii_only(text):
    """TEXT with the rest of Unicode escaped: python 2.7 cannot print it to a pipe, which is what the guest's log is."""
    text = text.decode("utf-8", "replace") if isinstance(text, bytes) else text
    return str(text.encode("ascii", "backslashreplace").decode("ascii"))


def native(value):
    """VALUE with python 2.7's unicode strings as str, which is what the rules ask of a string."""
    if sys.version_info[0] > 2:
        return value
    if isinstance(value, dict):
        return dict((native(name), native(inner)) for name, inner in value.items())
    if isinstance(value, list):
        return [native(inner) for inner in value]
    return value.encode("utf-8") if isinstance(value, type(u"")) else value


def read_reports(path):
    """The log's reports by mode (lane and server among them), and the number of lines that are not one."""
    reports, bad = {}, 0
    with io.open(path, encoding="utf-8", errors="replace") as log:
        for line in log:
            text = line.partition(MARK)[2].strip()
            # a job log also echoes the scripts that print these lines
            if not text.startswith("{"):
                continue
            try:
                report = native(json.loads(text))
                mode = report["mode"]
                if not isinstance(mode, str):
                    raise ValueError(mode)
            except (ValueError, KeyError):
                bad += 1
                continue
            reports.setdefault(mode, []).append(report)
    return reports, bad


def not_once(found):
    if not found:
        return "INCOMPLETE no report"
    if len(found) > 1:
        return "INCOMPLETE reported %d times" % len(found)
    return None


def judge_pf(when, block):
    """The verdict on one dump of the guest's packet filter, or None when only loopback and SSH passed."""
    lines = block.get("rules") if isinstance(block, dict) else None
    rules = [re.sub(r"^@\d+ ", "", line) for line in lines or [] if line.startswith("@")]
    if not rules:
        return "INCOMPLETE %s: missing" % when
    if block.get("enabled") is not True:
        return "FAIL %s: PF not enabled" % when
    for rule in rules:
        if not rule.startswith("block ") and not any(ssh.match(rule) for ssh in SSH_PASSES):
            return "FAIL %s: non-loopback pass: %s" % (when, rule)
    if "block drop all" not in rules:
        return "FAIL %s: no block drop all" % when
    return None


def judge_lane(found):
    """The verdict on what guest-run.sh recorded about the network, MIP and the keychain."""
    if not_once(found):
        return not_once(found)
    lane = found[0]
    verdicts = [v for v in (judge_pf(when, lane.get(when)) for when in ("pf_before", "pf_after")) if v]
    if verdicts:
        return ([v for v in verdicts if v.startswith("FAIL")] or verdicts)[0]
    mip = lane.get("mip")
    if not isinstance(mip, dict) or "installed" not in mip or "disabled" not in mip:
        return "INCOMPLETE mip: missing"
    if mip["installed"] and not mip["disabled"]:
        return "INCOMPLETE MIP active, so the run is not comparable: %s" % " ".join(mip.get("plugins") or [])
    if not lane.get("keychain"):
        return "INCOMPLETE keychain: no temporary default keychain"
    return "PASS"


def judge_lane_suites(found):
    """The verdict on the packet filter guest-run.sh dumped after the upstream suites ran under it."""
    if not_once(found):
        return not_once(found)
    return judge_pf("pf_after_suites", found[0].get("pf_after_suites")) or "PASS"


def unanswered(value):
    """The first "error: ..." a page gave as an item's answer: what it holds is no answer, so nothing is judged."""
    if isinstance(value, dict):
        for item in sorted(value):
            if isinstance(value[item], str) and value[item].startswith("error: "):
                return "%s %s" % (item, value[item])
    return None


def judge_server(found):
    if not_once(found):
        return not_once(found)
    if found[0].get("alive") is not True:
        return "INCOMPLETE server.py was not alive at the end"
    return "PASS"


def expected_checks():
    """The "<suite_id>\t<label>" of every check a complete upstream report holds, from the reviewed manifest:
    build/build-electron-probes.sh's copy beside this file, else the source tree's."""
    here = os.path.dirname(os.path.abspath(__file__))
    path = os.path.join(here, "baseline", "check", "expected", "checks.tsv")
    if not os.path.exists(path):
        path = os.path.join(here, "..", "..", "..", "tests", "electron", "expected", "checks.tsv")
    with open(path) as manifest:
        rows = [line.split("\t") for line in manifest.read().splitlines()[1:]]
    return ["%s\t%s" % (row[0], row[1]) for row in rows if row[3] == "always"]


def unfinished_run(report, expected):
    """Why REPORT is not one complete run of the suites, or None."""
    if report.get("status") != "ok":
        return "%s" % report.get("reason", "status %s" % report.get("status"))
    checks = report.get("checks")
    if not isinstance(checks, dict):
        return "no checks"
    for name, check in sorted(checks.items()):
        shown = name.replace("\t", " / ")
        value = check.get("value") if isinstance(check, dict) else None
        if value not in ("PASS", "FAIL"):
            return "%s is neither PASS nor FAIL" % shown
        if name not in expected and not (name.endswith("\t" + THREW) and value == "FAIL"):
            return "unknown check %s" % shown
    present = len([name for name in expected if name in checks])
    if present != len(expected):
        return "%d of %d checks" % (present, len(expected))
    return None


def judge_baseline(found):
    """The verdict on the upstream suites' runs, and the lines that classify every check once all runs are
    complete: stable passed in all, known-failing failed in all, flaky differed. A failing check fails nothing:
    the baseline records it."""
    if not found:
        return "INCOMPLETE no report", []
    runs = collections.OrderedDict((n, []) for n in range(1, BASELINE_RUNS + 1))
    for report in found:
        run = report.get("run")
        if run not in runs:
            return "INCOMPLETE unexpected run %s" % run, []
        runs[run].append(report)
    expected = expected_checks()
    known = frozenset(expected)
    for run, reports in runs.items():
        why = not_once(reports)
        why = why[len("INCOMPLETE "):] if why else unfinished_run(reports[0], known)
        if why:
            return "INCOMPLETE run %d: %s" % (run, why), []
    values = [reports[0]["checks"] for reports in runs.values()]
    names = expected + sorted(set(name for checks in values for name in checks) - known)
    stable, failing, flaky = [], [], []
    for name in names:
        seen = [checks[name]["value"] if name in checks else "-" for checks in values]
        if seen == ["PASS"] * BASELINE_RUNS:
            stable.append("  stable\t%s" % name)
        elif seen == ["FAIL"] * BASELINE_RUNS:
            failing.append("  known-failing\t%s" % name)
        else:
            flaky.append("  flaky\t%s\t%s" % (name, " ".join(seen)))
    verdict = "PASS (stable=%d, known-failing=%d, flaky=%d)" % (len(stable), len(failing), len(flaky))
    return verdict, stable + failing + flaky


# spec: tests/electron/baseline.md "Known failing" -- what failed in every run of the untraced host
KNOWN_FAILING = frozenset(["11-web-contents\ta failed load reports the failure"])
# spec: electron/tests/baseline/guest-stage1.sh -- the sets of passes each lane runs, and the unit programs
STAGE1_SETS = {"stage1-before": ("before",), "stage1-final": ("before", "after", "deferred")}
STAGE1_UNITS = ("download_race", "window_race", "main_process", "engine", "engine-wk", "host", "store_identifier")
# spec: electron/tests/unit/engine-cases.txt -- the cases that can be NOTRUN there for good. One that waits for its file isn't among
#       them, so until none does this lane is INCOMPLETE. tests/electron/engine-cases.sh holds this to the list
STAGE1_NOTRUN = {"engine-wk": "cache"}
STAGE1_PARTS = ("lane", "pass", "varying", "compare", "details", "unit", "downloads", "raw", "end")


def judge_webkit1(found):
    """Exactly one complete report, with precisely the reviewed failure."""
    expected = set(expected_checks())
    changed = set()
    runs = [one for one in found if isinstance(one, dict) and one.get("mode") == "webkit1-suites"
            and one.get("run") == 1]
    for one in runs:
        checks = one.get("checks")
        if not isinstance(checks, dict):
            continue
        for name, check in checks.items():
            value = check.get("value") if isinstance(check, dict) else None
            if name in expected or name.endswith("\t" + THREW):
                wanted = "FAIL" if name in KNOWN_FAILING else "PASS"
                if value in ("PASS", "FAIL") and value != wanted:
                    changed.add(name)
    if changed:
        return "FAIL changed checks: " + ", ".join(sorted(changed))
    if len(found) != 1 or len(runs) != 1:
        return "INCOMPLETE expected one WebKit1 run"
    if not KNOWN_FAILING <= expected:
        return "INCOMPLETE reviewed failure missing from manifest"
    reason = unfinished_run(runs[0], expected)
    return "INCOMPLETE " + reason if reason is not None else "PASS"


def judge_stage1(found):
    """The verdict on a stage-1 lane's lines. The guest judges with this too, under python 2.7. A crash in a before
    pass or in the downloads loop is the unmodified host's, which has one: it is told, and fails nothing."""
    wrong, missing, notes = [], [], []
    lanes = sorted(set(str(one.get("lane")) for one in found if one.get("part") == "lane"))
    if len(lanes) != 1 or lanes[0] not in STAGE1_SETS:
        return "INCOMPLETE no one lane: %s" % (" ".join(lanes) or "none")
    lane = lanes[0]
    for one in found:
        if one.get("part") not in STAGE1_PARTS:
            wrong.append("unknown part %s" % one.get("part"))

    def parts(which, **fields):
        return [one for one in found if one.get("part") == which
                and all(one.get(key) == value for key, value in fields.items())]

    def only(shown, reports):
        """The one report of a part that ran, or None and why."""
        if len(reports) != 1:
            missing.append("%s: %s" % (shown, "reported %d times" % len(reports) if reports else "no report"))
        elif reports[0].get("status") != "ok":
            missing.append("%s: %s" % (shown, reports[0].get("reason")))
        else:
            return reports[0]
        return None

    known = frozenset(expected_checks())
    complete = []
    for name in STAGE1_SETS[lane]:
        whole, short = 0, []
        for one in parts("pass", set=name):
            why = unfinished_run(one, known)
            shown = "%s pass %s" % (name, one.get("attempt"))
            if why:
                short.append("%s: %s" % (shown, why))
                if one.get("crashed"):
                    (notes if name == "before" else wrong).append("%s crashed" % shown)
                continue
            whole += 1
            complete.append("%s-%s" % (name, one.get("attempt")))
            failing = frozenset(check for check, seen in one["checks"].items() if seen["value"] == "FAIL")
            if failing != KNOWN_FAILING:
                wrong.append("%s: not the known failure alone: %s" % (shown, "; ".join(
                    ["%s fails" % check.replace("\t", " / ") for check in sorted(failing - KNOWN_FAILING)] +
                    ["%s passes" % check.replace("\t", " / ") for check in sorted(KNOWN_FAILING - failing)])))
        if whole != BASELINE_RUNS:
            missing.append("%s: %d of %d complete passes%s" % (name, whole, BASELINE_RUNS, "".join(
                " (%s)" % why for why in short)))
        elif short and name != "before":
            # no pass of the refactored host is retried
            missing.append("; ".join(short))
    varying = only("varying", parts("varying"))
    if varying:
        notes.append("%d of %d lanes vary" % (len(varying["lanes"]), varying["of"]))
    for name in STAGE1_SETS[lane][1:]:
        compared, details = only("%s traces" % name, parts("compare", set=name)), only(
            "%s checks" % name, parts("details", set=name))
        if compared and compared["differences"]:
            # spec: guest-stage1.sh -- a deferred event is another order, so only the checks are held to the before passes
            (wrong if name == "after" else notes).append("%s traces: %d difference(s)" % (name, compared["differences"]))
            # spec: electron/tests/trace/trace_compare.py reload_note -- for whoever reads the verdict, which it leaves as it is
            if compared.get("note"):
                notes.insert(0, "%s traces: %s" % (name, compared["note"]))
        if details and details["differences"]:
            wrong.append("%s checks: %d difference(s)" % (name, details["differences"]))
    for name in STAGE1_UNITS:
        said = [str(one.get("status")) for one in parts("unit", name=name)]
        notrun = STAGE1_NOTRUN.get(name)
        if said != ["PASS, %d NOTRUN: %s" % (len(notrun.split()), notrun) if notrun else "PASS"]:
            (wrong if [one for one in said if one.startswith("FAIL")] else missing).append(
                "unit %s: %s" % (name, " ".join(said) or "no report"))
    if lane == "stage1-before":
        loop = parts("downloads")
        crashes = [one.get("attempt") for one in loop if one.get("crashed")]
        for one in loop:
            if one.get("status") != "ok" and not one.get("crashed"):
                missing.append("downloads run %s: %s" % (one.get("attempt"), one.get("reason")))
        if not loop:
            missing.append("downloads: no report")
        notes.append("downloads alone: %d run(s), %s" % (
            len(loop), "crashed in run %s" % crashes[0] if crashes else "no crash"))
        failed = [str(one.get("attempt")) for one in loop if one.get("failed")]
        if failed:
            notes.append("a check failed in downloads run(s) %s" % " ".join(failed))
    # spec: electron/tests/baseline/stage1.py raw -- it says "printed" only after a trace's last line
    printed = set(one.get("name") for one in parts("raw", status="printed"))
    unprinted = [name for name in complete if name not in printed]
    if unprinted or not printed:
        missing.append("raw traces not printed: %s" % (" ".join(unprinted) or "all"))
    dropped = [str(one.get("name")) for one in parts("raw", status="dropped") if one.get("name") not in complete]
    if dropped:
        notes.append("raw traces of incomplete passes dropped: %s" % " ".join(dropped))
    if not parts("end"):
        missing.append("it did not reach its end")
    verdict = "FAIL " + "; ".join(wrong + missing) if wrong else "INCOMPLETE " + "; ".join(missing) if missing else "PASS"
    return "%s (%s: %s)" % (verdict, lane, "; ".join(notes)) if notes else verdict


def judge(found, rules):
    """One mode's verdict, "PASS", "FAIL ..." or "INCOMPLETE ...", from its reports."""
    if not rules:
        return "INCOMPLETE no rules"
    if not_once(found):
        return not_once(found)
    report = found[0]
    if report.get("status") != "ok":
        return "INCOMPLETE %s" % report.get("reason", "status %s" % report.get("status"))
    checks = report.get("checks")
    if not isinstance(checks, dict):
        return "INCOMPLETE no checks"
    # a RULES file that imports this module has its own Candidates class, so not isinstance
    candidates = getattr(rules, "candidates", None)
    known = rules.names() if candidates else [name for name, _, _ in rules]
    for name in checks:
        if name not in known:
            return "FAIL %s: unknown check" % name
    if not candidates:
        return judge_checks(checks, rules)
    each = [(candidate, judge_checks(checks, table)) for candidate, table in candidates.items()]
    kinds = [verdict.split()[0] for _, verdict in each]
    kind = "PASS" if "PASS" in kinds else "FAIL" if "FAIL" in kinds else "INCOMPLETE"
    return "%s (%s)" % (kind, "; ".join("%s: %s" % pair for pair in each))


def judge_checks(checks, rules):
    """The verdict of RULES on CHECKS, whose names are all known."""
    incomplete, unavailable = None, []
    for name, predicate, needs_control in rules:
        check = checks.get(name)
        if not isinstance(check, dict) or "value" not in check:
            incomplete = incomplete or "INCOMPLETE %s: missing" % name
        elif hasattr(predicate, "unavailable") and isinstance(check["value"], dict) and predicate.unavailable(check["value"]):
            unavailable.append("%s: unavailable, value %s" % (name, json.dumps(check["value"])))
        elif hasattr(predicate, "leak") and isinstance(check["value"], dict) and predicate.leak(check["value"]):
            return "FAIL %s: value %s" % (name, json.dumps(check["value"]))
        elif unanswered(check["value"]):
            incomplete = incomplete or "INCOMPLETE %s: no answer: %s" % (name, unanswered(check["value"]))
        elif needs_control and check.get("control") is None:
            incomplete = incomplete or "INCOMPLETE %s: no positive control" % name
        elif needs_control and not check["control"]:
            if getattr(predicate, "inventory", False):
                unavailable.append("%s: unavailable, positive control did not hold" % name)
            else:
                incomplete = incomplete or "INCOMPLETE %s: positive control did not hold" % name
        else:
            try:
                held = predicate(check["value"])
            except Exception as error:
                return "FAIL %s: %r" % (name, error)
            if not held and getattr(predicate, "inventory", False):
                unavailable.append("%s: unavailable, value %s" % (name, json.dumps(check["value"])))
            elif not held:
                return "FAIL %s: value %s" % (name, json.dumps(check["value"]))
            # what the predicate's "held" rests on, where it has such a premise
            elif hasattr(predicate, "premise") and not predicate.premise[0](check["value"]):
                incomplete = incomplete or "INCOMPLETE %s: %s" % (name, predicate.premise[1])
            # the same, where there is more than one thing it rests on: the predicate says which did not hold
            elif hasattr(predicate, "unexplained") and predicate.unexplained(check["value"]):
                incomplete = incomplete or "INCOMPLETE %s: %s" % (name, predicate.unexplained(check["value"]))
    if incomplete:
        return incomplete
    return "PASS (%s)" % "; ".join(unavailable) if unavailable else "PASS"


def unfinished(reports, bad):
    """The "MODE: REASON" of each mode that did not finish. "page did not load" is excused only when the same
    log's session reported page_loaded false: then it is the host's WebKit that loads no page."""
    session = reports.get("session", [])
    checks = session[0].get("checks") if len(session) == 1 else None
    host_loads_none = isinstance(checks, dict) and (checks.get("page_loaded") or {}).get("value") is False
    stopped = []
    for mode, found in sorted(reports.items()):
        for report in found:
            reason = report.get("reason", "status %s" % report.get("status"))
            excused = reason == "page did not load" and host_loads_none
            if mode not in NOT_MODES and report.get("status") != "ok" and not excused:
                stopped.append("%s: %s" % (mode, reason))
    if bad:
        stopped.append("log: %d unreadable ELECTRON-PROBE lines" % bad)
    return stopped


def main():
    parser = argparse.ArgumentParser(description="Verdicts from a run's ELECTRON-PROBE lines.")
    parser.add_argument("log")
    parser.add_argument("--rules")
    parser.add_argument("--unfinished", action="store_true")
    args = parser.parse_args()
    if args.unfinished:
        stopped = unfinished(*read_reports(args.log))
        for line in stopped:
            print(line)
        return 1 if stopped else 0
    table = RULES
    if args.rules:
        scope = {}
        with open(args.rules) as source:
            exec(compile(source.read(), args.rules, "exec"), scope)
        table = scope["RULES"]
    reports, bad = read_reports(args.log)
    verdicts, session_failed = [], False
    for mode, rules in table.items():
        verdict = judge(reports.get(mode, []), rules)
        if session_failed:
            verdict = "INCOMPLETE session failed"
        elif mode == "session":
            session_failed = verdict != "PASS"
        verdicts.append((mode, verdict))
    verdicts += [(mode, "FAIL unknown mode") for mode in reports if mode not in table and mode not in NOT_MODES]
    verdicts.append(("lane", judge_lane(reports.get("lane", []))))
    verdicts.append(("server", judge_server(reports.get("server", []))))
    verdicts.append(("lane-suites", judge_lane_suites(reports.get("lane-suites", []))))
    if session_failed:
        baseline, classified = "INCOMPLETE session failed", []
    else:
        baseline, classified = judge_baseline(reports.get("baseline", []))
    verdicts.append(("baseline", baseline))
    if bad:
        verdicts.append(("log", "INCOMPLETE %d unreadable ELECTRON-PROBE lines" % bad))
    for mode, verdict in verdicts:
        print("%s: %s" % (mode, verdict))
        if mode == "baseline":
            for line in classified:
                print(line)
    kinds = [verdict.split()[0] for _, verdict in verdicts]
    final = "FAIL" if "FAIL" in kinds else "INCOMPLETE" if "INCOMPLETE" in kinds or not kinds else "PASS"
    stage1 = judge_stage1(reports["stage1"]) if "stage1" in reports else "PASS"
    if "stage1" in reports:
        print("stage1: %s" % stage1)
    print("stage0: %s" % final)
    return 0 if final == "PASS" and stage1.split()[0] == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
