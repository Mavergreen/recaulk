# platform: host-agnostic -- python3; GUEST_PYTHON also runs the verifier as the guest does, under python 2.7
# spec: electron/tests/stage2/verify.py, rows.py -- one whole log passes, and nothing less does: what is missing, cut short, crashed,
#       late, uncontrolled or of another WebKit, network or user is INCOMPLETE, and a wrong answer is FAIL beside any of it
import copy
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
PROBES = os.path.join(HERE, os.pardir, "probes")
sys.path[:0] = [HERE, PROBES]
import rows  # noqa: E402
import verify as probes  # noqa: E402

PYTHON = os.environ.get("GUEST_PYTHON", sys.executable)
RULES = ["@0 block drop all", "@1 pass in quick inet proto tcp from any to any port = ssh flags any no state",
         "@2 pass out quick inet proto tcp from any port = ssh to any flags any no state"]
ON = {"enabled": True, "status": ["Status: Enabled"], "rules": RULES}
LANE = {"mode": "lane", "pf_before": ON, "pf_after": ON}
AFTER = {"mode": "lane-stage2-facts", "pf_after_stage2-facts": ON}
USER = {"mode": "fresh-user", "user": "freshprobe", "uid": 791, "home": "/Users/freshprobe", "made_by_this_run": True, "admin": False,
        "console": "freshprobe", "session": "Aqua", "webkit_before": None}
WEBKIT = {"version": probes.AQUA_WEBKIT, "mapped_current_version": probes.AQUA_WEBKIT_MAPPED,
          "path": "/System/Library/Frameworks/WebKit.framework/Versions/A/WebKit"}
KINDS = ("cookie", "local_storage", "indexed_db", "caches", "service_worker", "credentials")
STORES = ("default", "persist:one", "persist:two")


def cell(prompt="null", post="before", sent=True):
    return {"sent": sent, "prompt": prompt if sent else "not called", "post": post if sent else "never"}


def drawn():
    return {"loaded": True, "ticks": 9, "snapshot": {"width": 400, "height": 300, "share": 1.0}, "pdf": {"header": "%PDF-1.3", "bytes": 4000}}


def found(bundle, without=(), credentials=True):
    """What each store of BUNDLE answers when it holds its own, but for the stores WITHOUT."""
    return dict((store, dict((kind, "absent" if store in without or kind == "credentials" and not credentials else "%s/%s" % (bundle, store))
                             for kind in KINDS)) for store in STORES)


def frame(name):
    return {"preload": True, "page_sees": "undefined", "handler_in_page": "undefined", "reply": "own", "frame_info": "right"}


def scheme(origin):
    return {"loaded": True, "origin": origin, "secure": True, "fetch": "ok", "push_state": "ok", "cookie": "ok", "local_storage": "ok",
            "indexed_db": "ok", "subtle": "ok", "websocket": "ok"}


STARTED = dict.fromkeys(("page", "preload", "private"), True)
CLOSING = dict((how, dict((event, cell()) for event in rows.EVENTS)) for how in rows.CLOSINGS)
CLOSING["close"]["beforeunload"] = cell(sent=False)
CLOSING["close"]["unload"] = cell(post="never")
GOOD = {
    "f1": {"started": STARTED, "loads": {"Cphg": 60, "Chpg": 40}, "restored": {"orders": {"Cph": 11, "Chp": 1}, "same_site": 10, "cross_site": 2},
           "page_refused": {"reached": True, "answer": None, "preload_same_document": True}, "crossed": {"loads": 18, "restored": 2}},
    "f2": {"closing": CLOSING, "loaded": cell("answered"), "crossed": True},
    "f3": {"pairs": {"pairs": 1000, "seen": 2000, "first_wrong": None}, "reversed": {"first_wrong": 0}},
    "f4": {"windowless": drawn(), "windowed": drawn()},
    "f5": {"started": STARTED, "child": {"opener_bridge": True, "own_bridge": True, "own_secret": True, "opener": True}, "blank": {"scripts_ran": False},
           "denied": {"asked": True, "null": True},
           "early": {"root": False, "zoom": [1, 1.5], "css": "ok", "style": ["rgb(4, 5, 6)", "7px"]}},
    "f6": {"drops": {"posted": 60, "entered": 58, "dropped": 52, "found": 52, "entered_to_drop_ms": [1] * 50 + [40, 900]}, "slow": {"dropped": 3, "found": 0},
           "simulated": {"dropped": 10, "found": 10, "slow_dropped": 3, "slow_found": 0},
           "file_time": {"stat": 1000000000000, "file": 1000000000000, "now": 1798300000000}},
    "f7": {"history": {"before": ["/1", "/2", "/3"], "after": ["/1", "/2", "/3"], "at_before": 1, "at_after": 1},
           "bad_state": {"raised": False, "entries": 0}, "reload": {"before": ["/1", "/2", "/3"], "after": ["/1", "/2", "/3"]}},
    "f8": {"back": {"persisted": True, "state_kept": True}, "reload": {"persisted": False, "state_kept": False}},
    "f9": {"page": "blocked", "worlds": {"preload": "ran", "private": "ran"}, "string_preload": "ran", "without_policy": "ran"},
    "f10": {"image": "shown", "fetch": "failed", "allowed": {"image": "shown", "fetch": "read"}},
    "f11": {"progress": {"steps": 12, "completed": 4000000, "total": 4000000, "main_thread": False}, "file": {"bytes": 4000000, "served": 4000000}},
    "f12": {"no_handler": "denied", "handler_denies": {"asked": True, "geolocation": "denied"}, "notifications": "denied",
            "handler_grants": {"asked": True, "geolocation": "timed out"}},
    "f13": {"same_document": {"pushState": 0, "fragment": 0}, "document_open": {"commits": 0, "injected_again": True, "same_window": True, "same_document": True},
            "navigation": {"commits": 1, "injected_again": True}},
    "f14": {"started": STARTED, "utf8": {"to_host": True, "to_page": True}, "shift_jis": {"character_set": "Shift_JIS", "to_host": True, "to_page": True},
            "euc_jp": {"character_set": "EUC-JP", "to_host": True, "to_page": True}, "raw": {"shift_jis": "changed", "euc_jp": "changed"},
            "raw_back": {"shift_jis": "unchanged", "euc_jp": "unchanged"}},
    "f15": dict(((state, {"began": True, "tried": ["script"], "without_call": True, "after_call": state == "popup"}) for state in rows.STATES),
                call=True),
    "f16": {"sandboxed": {"claim": "null", "commit": True, "header": True}, "plain": {"claim": "answered", "commit": True}},
    "p1-write": {"before": dict((store, dict.fromkeys(KINDS, "absent")) for store in STORES), "found": found("a")},
    "p1-other": {"before": dict((store, dict.fromkeys(KINDS, "absent")) for store in STORES), "found": found("b")},
    "p1-again": {"found": found("a", credentials=False)},
    "p1-clear": {"primed": found("a"), "found": found("a", ["persist:one"])},
    "p1-after": {"found": found("a", ["persist:one"], credentials=False)},
    "p5": {"frames": dict((name, frame(name)) for name in rows.FRAMES), "crossing": {"tried": 13, "accepted": 0, "heard": 0},
           "main_only": {"main": True, "others": 0, "frames": len(rows.FRAMES) + 2},
           "twins": {"bound_alike": True, "replay_accepted": True, "replies_own": True, "scripts_own": True, "told_by_asking": True,
                     "told_after_leaving": True}},
    "p6": {"scheme": scheme("eapp://bundle"), "foreign": {"fetch": "failed", "frame": "blocked", "image": "blocked"}, "own": dict.fromkeys(("fetch", "frame", "image"), "read"),
           "other_session": {"loaded": False},
           "http": scheme("http://127.0.0.1:8080"), "https": dict(scheme("https://127.0.0.1:4433"), websocket="failed: insecure")},
    "leak": {"closed": {"start": 1, "most": 4, "end": 1, "made": 100, "grown_mb": 31.5}, "left_open": {"before": 1, "during": 11}},
}


def report(name, checks=None, **changes):
    return dict({"run": name, "status": "ok", "reason": None, "webkit": WEBKIT, "user": "freshprobe", "seconds": 9.5,
                 "checks": copy.deepcopy(GOOD[name]) if checks is None else checks}, **changes)


def never_began(state, tried=("script", "click"), call=True):
    """F15's report where STATE never began."""
    checks = copy.deepcopy(GOOD["f15"])
    checks.update({state: {"began": False, "tried": list(tried), "without_call": False, "after_call": False}, "call": call})
    return report("f15", checks)


def no_drag(entered=0, let_go=(), posted=20, **simulated):
    """F6's report where the page saw no posted drag dropped, though the view had ENTERED of them, and LET_GO, their times."""
    checks = {"drops": {"posted": posted, "entered": entered, "dropped": 0, "found": 0, "entered_to_drop_ms": list(let_go)}, "slow": {"dropped": 0, "found": 0},
              "simulated": dict(GOOD["f6"]["simulated"], **simulated), "file_time": GOOD["f6"]["file_time"]}
    return report("f6", checks)


def reports(**changes):
    """Every run's good report but for those of CHANGES, named with _ for -; None leaves one out."""
    made = []
    for name, _, _ in rows.RUNS:
        one = changes.get(name.replace("-", "_"), report(name))
        made += [] if one is None else [one]
    return made


def changed(name, path, value):
    """NAME's report with the value at PATH, names split by "/", replaced; or taken out when it is None."""
    one = report(name)
    inner = one["checks"]
    parts = path.split("/")
    for part in parts[:-1]:
        inner = inner[part]
    if value is None:
        del inner[parts[-1]]
    else:
        inner[parts[-1]] = value
    return {name.replace("-", "_"): one}


def lines(made, lane=LANE, after=AFTER, user=USER, gaps=rows.GAPS):
    around = [probes.MARK + json.dumps(one) for one in (user, lane) if one] + ([] if gaps is None else [rows.gaps_line(gaps)])
    return around + [line for one in made for line in rows.pieces(one)] + ([probes.MARK + json.dumps(after)] if after else [])


class Case(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="test-stage2-verify.")
        self.addCleanup(shutil.rmtree, self.dir)

    def run_it(self, log):
        """verify.py's exit status and output, without a process for each."""
        kept, sys.stdout = sys.stdout, (io.StringIO if sys.version_info[0] > 2 else io.BytesIO)()
        try:
            status = rows.verdicts(log)
            return status, sys.stdout.getvalue()
        finally:
            sys.stdout = kept

    def judge(self, said):
        log = os.path.join(self.dir, "log")
        with open(log, "w") as out:
            out.write("".join("%s\r\n" % line for line in ["some noise"] + said))
        status, out = self.run_it(log)
        found = out.splitlines()
        self.assertEqual(status, 0 if found[-1].startswith("stage2-facts: PASS") else 1, out)
        verdicts = {}
        for line in found:
            if not line.startswith(" "):
                name, _, words = line.partition(": ")
                self.assertNotIn(name, verdicts)
                verdicts[name] = words
        return verdicts

    def kind(self, verdicts, name):
        return verdicts[name].split()[0]


class ProgramTest(Case):
    def test_the_program_says_the_same(self):
        log = os.path.join(self.dir, "log")
        for made in (reports(), reports(f3=None), reports(f9=report("f9", status="incomplete", reason=u"isn\u2019t"))):
            with open(log, "w") as out:
                out.write("\n".join(lines(made)) + "\n")
            p = subprocess.Popen([PYTHON, "-B", os.path.join(HERE, "verify.py"), log], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            out, err = [text.decode("ascii") for text in p.communicate()]
            self.assertEqual((p.returncode, out, err), self.run_it(log) + ("",))


class WholeTest(Case):
    def test_the_good_log_passes_with_a_verdict_for_each_row(self):
        found = self.judge(lines(reports()))
        self.assertEqual(found["stage2-facts"], "PASS")
        self.assertEqual(set(found), set([row.name for row in rows.ROWS] + ["fresh-user", "network filter", "allowed gaps", "stage2-facts"]))
        self.assertEqual(set(words.split()[0] for words in found.values()), {"PASS"}, found)

    def test_the_rows_are_the_plans(self):
        self.assertEqual([row.name for row in rows.ROWS], ["F%d" % n for n in range(1, 17)] + ["P1", "P5", "P6", "Leak"])
        self.assertEqual([row.name for row in rows.ROWS if row.stops == "stops the design"], ["F1", "F3", "Leak"])
        self.assertEqual(sorted(name for row in rows.ROWS for name in row.runs), sorted(name for name, _, _ in rows.RUNS))

    def test_every_line_taken_out_changes_the_verdict(self):
        whole = lines(reports())
        for n in range(len(whole)):
            found = self.judge(whole[:n] + whole[n + 1:])
            self.assertEqual(found["stage2-facts"].split()[0], "INCOMPLETE", whole[n][:60])

    def test_an_empty_log_names_every_row(self):
        found = self.judge([])
        self.assertEqual(set(words.split()[0] for words in found.values()), {"INCOMPLETE"})
        self.assertEqual(len(found), len(rows.ROWS) + 4)


class ProgramsTest(unittest.TestCase):
    def test_the_programs_have_the_planned_runs_and_no_other(self):
        had = []
        for name in ("facts.m", "p1.m", "p5.m", "p6.m"):
            with io.open(os.path.join(HERE, name), encoding="utf-8") as source:
                table = source.read().split("// runs begin")[1].split("// runs end")[0]
            had += re.findall(r'\{"([^"]+)", \w+\}', table)
        self.assertEqual(sorted(had), sorted(name for name, _, _ in rows.RUNS))

    def test_each_check_that_is_judged_is_one_a_program_writes(self):
        said = ""
        for name in ("facts.m", "p1.m", "p5.m", "p6.m"):
            with io.open(os.path.join(HERE, name), encoding="utf-8") as source:
                said += source.read()
        for run, checks in GOOD.items():
            for check in checks:
                self.assertIn('@"%s"' % check, said, run)

    def test_the_worlds_scripts_are_joined_as_their_own_tests_join_them(self):
        def text(*path):
            with io.open(os.path.join(HERE, os.pardir, os.pardir, *path), encoding="utf-8") as source:
                return source.read()
        bridge, env = text("tests", "stage2", "bridge.m"), text("tests", "js", "worlds-env.js")
        ours = re.search(r'stringWithFormat:@"(\(function \(module\).*?)", (.*?)\];', bridge, re.S)
        self.assertEqual(re.sub(r"\s+", " ", ours.group(2)), 'file(@"clone.js"), file(@"world-common.js"), '
                         'file([NSString stringWithFormat:@"world-%@.js", world]), json(argument)')
        theirs = re.search(r"return `(\(function \(module\).*?)`;", env, re.S).group(1)
        for name in ("read('clone.js')", "read('world-common.js')", "read(`world-${world}.js`)"):
            self.assertIn("${%s}" % name, theirs)
            theirs = theirs.replace("${%s}" % name, "%@")
        self.assertEqual(ours.group(1), re.sub(r"\$\{\s*JSON\.stringify\(argument\)\}", "%@", theirs))
        for world in ("page", "preload", "private"):
            takes = re.search(r"^function \(\{ (.*?) \}\) \{", text("runtime", "js", "world-%s.js" % world), re.M).group(1).split(", ")
            given = re.search(r'script\(@"%s", @\{(.*?)\}\)( forKey|\n)' % world, bridge, re.S).group(1)
            self.assertEqual(set(takes), set(re.findall(r'@"(\w+)":', given)) - {"electron", "node", "path", "source"}, world)

    def test_what_may_leave_a_question_on_the_screen_comes_last(self):
        # f12 has the system asked where it is; the two before it need the pointer
        self.assertEqual([name for name, _, _ in rows.RUNS][-3:], ["f15", "f6", "f12"])


class ShortTest(Case):
    def test_what_did_not_finish_is_incomplete(self):
        for name, _, _ in rows.RUNS:
            key, row = name.replace("-", "_"), rows.row_of(name)
            cut = report(name, checks={})
            for said, change in (("no report", None), ("crashed: signal 11", report(name, status="incomplete", reason="crashed: signal 11")),
                                 ("timeout", dict(cut, status="incomplete", reason="timeout")), ("no check", cut),
                                 ("another WebKit", report(name, webkit=dict(WEBKIT, version="9537.78.2"))),
                                 ("another WebKit", report(name, webkit=None)), ("ran as vagrant", report(name, user="vagrant")),
                                 ("not of the shape", report(name, checks=dict((check, 7) for check in GOOD[name])))):
                found = self.judge(lines(reports(**{key: change})))
                self.assertEqual(self.kind(found, row.name), "INCOMPLETE", (name, said, found[row.name]))
                self.assertIn(said, found[row.name], name)
                self.assertEqual(found["stage2-facts"].split()[0], "INCOMPLETE")
                others = [words for other, words in found.items() if other not in (row.name, "stage2-facts")]
                self.assertEqual(set(words.split()[0] for words in others), {"PASS"}, (name, found))

    def test_each_check_is_needed(self):
        for name in GOOD:
            for check in GOOD[name]:
                found = self.judge(lines(reports(**changed(name, check, None))))
                self.assertEqual(self.kind(found, rows.row_of(name).name), "INCOMPLETE", (name, check))
                self.assertIn(check, found[rows.row_of(name).name])

    def test_a_line_the_log_cut_or_doubled(self):
        whole = lines(reports())
        for n, line in enumerate(whole):
            if rows.MARK in line:
                self.assertEqual(self.judge(whole[:n] + [line[:-9]] + whole[n + 1:])["stage2-facts"].split()[0], "INCOMPLETE")
        found = self.judge(whole + rows.pieces(report("f9")))
        self.assertEqual(found["F9"], "INCOMPLETE reported 2 times: f9")

    def test_a_report_of_many_pieces_is_whole_or_nothing(self):
        big = report("f9", padding="x" * 3 * rows.PIECE)
        self.assertEqual(self.judge(lines(reports(f9=big)))["stage2-facts"], "PASS")
        pieces = rows.pieces(big)
        self.assertGreater(len(pieces), 3)
        for n in range(len(pieces)):
            said = lines(reports(f9=None)) + pieces[:n] + pieces[n + 1:]
            self.assertEqual(self.kind(self.judge(said), "F9"), "INCOMPLETE", n)

    def test_text_that_is_not_ascii_ends_no_verdict(self):
        odd = report("f9", status="incomplete", reason=u"the certificate isn\u2019t valid")
        self.assertIn("isn\\u2019t", self.judge(lines(reports(f9=odd)))["F9"])
        odd = report("f12", checks=dict(GOOD["f12"], notifications=u"\u00e9"))
        self.assertEqual(self.kind(self.judge(lines(reports(f12=odd))), "F12"), "INCOMPLETE")


class AroundTest(Case):
    def test_the_network_filter(self):
        off = dict(ON, enabled=False)
        for lane, after in ((dict(LANE, pf_before=off), AFTER), (dict(LANE, pf_after=off), AFTER), (LANE, {"mode": AFTER["mode"], "pf_after_stage2-facts": off}),
                            (None, AFTER), (LANE, None)):
            found = self.judge(lines(reports(), lane=lane, after=after))
            self.assertEqual((self.kind(found, "network filter"), self.kind(found, "stage2-facts")), ("INCOMPLETE", "INCOMPLETE"))

    def test_the_fresh_user(self):
        for change, why in (({"user": "vagrant"}, "vagrant"), ({"admin": True}, "administrator"), ({"session": "Background"}, "Background"),
                            ({"console": "vagrant"}, "console"), ({"webkit_before": ["WebsiteData"]}, "WebsiteData"),
                            ({"made_by_this_run": False}, "made")):
            found = self.judge(lines(reports(), user=dict(USER, **change)))
            self.assertEqual((self.kind(found, "fresh-user"), self.kind(found, "stage2-facts")), ("INCOMPLETE", "INCOMPLETE"), change)
            self.assertIn(why, found["fresh-user"])
        found = self.judge(lines(reports(), user=None))
        self.assertEqual(found["fresh-user"], "INCOMPLETE no report")
        for name in USER:
            if name != "mode":
                without = dict((key, value) for key, value in USER.items() if key != name)
                self.assertEqual(self.kind(self.judge(lines(reports(), user=without)), "fresh-user"), "INCOMPLETE", name)


# RUN, the check's path, a wrong answer: each is FAIL, whatever else is missing
WRONG = [
    ("f1", "loads", {"Cphg": 99, "pChg": 1}), ("f1", "loads", {"Cphg": 99, "Cpgh": 1}), ("f1", "loads", {"Cphg": 99, "Cgph": 1}),
    ("f1", "loads", {"Cphg": 99, "Cpg": 1}), ("f1", "loads", {"Cphg": 99, "Cphgx": 1}), ("f1", "restored/orders", {"Cph": 11, "phC": 1}),
    ("f12", "no_handler", "timed out"), ("f12", "handler_denies/geolocation", "timed out"), ("f6", "simulated/found", 9),
    ("f3", "pairs/first_wrong", 1412), ("f3", "pairs/seen", 1999),
    ("f4", "windowless/loaded", False), ("f4", "windowless/ticks", 1), ("f4", "windowless/snapshot", False),
    ("f4", "windowless/snapshot/share", 0.2), ("f4", "windowless/pdf", False), ("f4", "windowless/pdf/header", "<html>"),
    ("f5", "child/own_bridge", False), ("f5", "child/own_secret", False), ("f5", "child/opener", False),
    ("f6", "drops/found", 51), ("f7", "history/after", ["/3"]), ("f7", "history/after", []), ("f7", "history/at_after", 0),
    ("f9", "worlds/preload", "blocked"), ("f9", "worlds/private", "blocked"), ("f9", "string_preload", "blocked"),
    ("f11", "progress/completed", 0), ("f12", "no_handler", "given"), ("f12", "no_handler", "unavailable"),
    ("f12", "handler_denies/geolocation", "given"), ("f12", "handler_denies/asked", False), ("f12", "notifications", "granted"),
    ("f13", "same_document/pushState", 1), ("f13", "same_document/fragment", 1),
    ("f14", "shift_jis/to_host", False), ("f14", "euc_jp/to_page", False), ("f16", "sandboxed/claim", "answered"), ("f16", "sandboxed/commit", False),
    ("p5", "frames/srcdoc/preload", False), ("p5", "frames/data/page_sees", "object"), ("p5", "frames/main/handler_in_page", "object"),
    ("p5", "frames/opaque/reply", "another's"), ("p5", "frames/other_origin/frame_info", "wrong"), ("p5", "crossing/accepted", 1), ("p5", "crossing/heard", 1),
    ("p6", "scheme/secure", False), ("p6", "scheme/subtle", "failed"), ("p6", "scheme/websocket", "failed"), ("p6", "scheme/origin", "null"),
    ("p6", "foreign/fetch", "read"), ("p6", "foreign/frame", "read"), ("p6", "foreign/image", "read"), ("p6", "other_session/loaded", True),
    ("leak", "closed/end", 2),
]
for _kind in KINDS:
    WRONG += [("p1-write", "before/persist:two/" + _kind, "a/persist:one"), ("p1-write", "found/persist:one/" + _kind, "a/persist:two"),
              ("p1-write", "found/default/" + _kind, "a/persist:two"), ("p1-other", "before/persist:one/" + _kind, "a/persist:one"),
              ("p1-other", "before/default/" + _kind, "a/default"), ("p1-again", "found/persist:one/" + _kind, "b/persist:one"),
              ("p1-clear", "found/persist:one/" + _kind, "a/persist:two"), ("p1-clear", "found/persist:one/" + _kind, "b/persist:one"),
              ("p1-clear", "found/persist:two/" + _kind, "absent"), ("p1-after", "found/persist:one/" + _kind, "b/persist:one")]
    if _kind != "credentials":  # which a relaunch may end, and the public clear may leave: both are only told
        WRONG += [("p1-again", "found/default/" + _kind, "absent"), ("p1-after", "found/default/" + _kind, "absent"),
                  ("p1-clear", "found/persist:one/" + _kind, "a/persist:one"), ("p1-after", "found/persist:one/" + _kind, "a/persist:one")]

# and a control that is not what it must be: INCOMPLETE
UNCONTROLLED = [
    ("f1", "loads", {"Cphg": 99}), ("f1", "restored/same_site", 9), ("f1", "restored/cross_site", 1), ("f1", "page_refused/answer", "{}"), ("f1", "page_refused/reached", False),
    ("f1", "page_refused/preload_same_document", False), ("f2", "loaded/prompt", "null"), ("f2", "loaded/post", "never"),
    ("f2", "closing/reload/pagehide", None), ("f2", "closing/close", None), ("f2", "closing/reload/unload/post", "perhaps"),
    ("f1", "crossed/loads", 0), ("f2", "crossed", False),
    ("f12", "handler_denies/geolocation", "no answer"), ("f12", "no_handler", "no answer"), ("f12", "handler_grants/geolocation", "no answer"),
    ("p5", "frames/srcdoc/page_sees", "no answer"), ("p5", "frames/data/handler_in_page", "no answer"), ("p5", "frames/main/reply", "none"),
    ("p5", "crossing/tried", 12), ("p5", "twins/told_by_asking", "no answer"), ("p5", "twins/told_after_leaving", None),
    ("p6", "own/fetch", "failed"), ("p6", "own/frame", "blocked"), ("p6", "own/image", "failed"),
    ("f6", "drops/entered", None), ("f6", "drops/entered", 51), ("f6", "drops/entered_to_drop_ms", [1] * 51), ("f15", "popup/tried", None),
    ("f3", "reversed/first_wrong", False), ("f3", "pairs/pairs", 10), ("f4", "windowed/ticks", 0), ("f4", "windowed/pdf", False),
    ("f1", "started/page", False), ("f5", "started/page", "no answer"), ("f14", "started/preload", False), ("f14", "started/private", 1),
    ("f5", "child/opener_bridge", False), ("f14", "utf8/to_host", False), ("f14", "utf8/to_page", False),
    ("f5", "denied/asked", False), ("f5", "denied/null", False), ("f5", "blank/scripts_ran", "maybe"),
    ("f6", "drops", {"posted": 49, "entered": 49, "dropped": 49, "found": 49, "entered_to_drop_ms": [1] * 49}), ("f6", "slow/found", 3), ("f6", "slow/dropped", 0),
    ("f7", "history/before", ["/1"]), ("f7", "reload/after", ["/1"]), ("f7", "bad_state", None), ("f8", "back/persisted", "x"), ("f8", "reload/persisted", True),
    ("f8", "reload/state_kept", True), ("f9", "page", "timeout"), ("f9", "without_policy", "blocked"),
    ("f10", "allowed/image", "failed"), ("f10", "allowed/fetch", "failed"), ("f10", "image", "timeout"), ("f11", "file/bytes", 3), ("f11", "progress/main_thread", 1),
    ("f12", "handler_grants/asked", False), ("f12", "handler_grants/geolocation", "denied"),
    ("f13", "navigation/commits", 0), ("f13", "navigation/injected_again", False), ("f13", "document_open/injected_again", "maybe"),
    ("f14", "raw/shift_jis", "same"), ("f14", "raw/euc_jp", "same"), ("f14", "euc_jp/character_set", "UTF-8"),
    ("f16", "plain/claim", "null"), ("f16", "sandboxed/header", False),
    ("p1-write", "found/default/cookie", "absent"), ("p1-write", "found/persist:two/caches", "unavailable"), ("p1-other", "found/default/indexed_db", "absent"),
    ("p1-clear", "primed/persist:one/credentials", "absent"), ("p1-again", "found/default/service_worker", "error: x"),
    ("f4", "windowed/snapshot", False),
    ("p5", "main_only/main", False), ("p5", "main_only/others", 2), ("p5", "main_only/frames", 1), ("p5", "crossing/tried", 0), ("p5", "frames/srcdoc", None),
    ("p6", "https/subtle", "failed"), ("p6", "http/websocket", "failed"), ("p6", "http", None), ("p6", "https/loaded", False), ("p6", "scheme/loaded", False), ("p6", "foreign/fetch", "timeout"),
    ("leak", "left_open/during", 9), ("leak", "closed/made", 99), ("leak", "closed/most", 1),
] + [("f15", state + "/" + part, False) for state in rows.STATES for part in ("began", "without_call")]


class AnswerTest(Case):
    def test_a_wrong_answer_fails_beside_whatever_is_missing(self):
        for name, path, value in WRONG:
            row = rows.row_of(name).name
            change = changed(name, path, value)
            found = self.judge(lines(reports(**change)))
            self.assertEqual((self.kind(found, row), self.kind(found, "stage2-facts")), ("FAIL", "FAIL"), (name, path, value, found[row]))
            one, = change.values()
            one.update(status="incomplete", reason="timeout")
            others = dict((other.replace("-", "_"), None) for other in GOOD if other != name)
            found = self.judge(lines(reports(**dict(others, **change)), after=None, user=None))
            self.assertEqual((self.kind(found, row), self.kind(found, "stage2-facts")), ("FAIL", "FAIL"), (name, path, value))

    def test_a_control_that_did_not_hold_is_incomplete(self):
        for name, path, value in UNCONTROLLED:
            row = rows.row_of(name).name
            found = self.judge(lines(reports(**changed(name, path, value))))
            self.assertEqual((self.kind(found, row), self.kind(found, "stage2-facts")), ("INCOMPLETE", "INCOMPLETE"), (name, path, value, found[row]))

    def test_the_allowed_gaps_are_told_and_nothing_else_is_one(self):
        both = never_began("popup")
        both["checks"]["fullscreen"].update(began=False, tried=["script", "click"], without_call=False, after_call=False)
        for change, words in ((dict(f6=no_drag()), "F6: no drag arrived"), (dict(f15=never_began("pointer_lock")), "F15: pointer_lock never began"),
                              (dict(f15=both, f6=no_drag()), "F6: no drag arrived; F15: fullscreen never began, popup never began")):
            found = self.judge(lines(reports(**change)))
            self.assertEqual(found["stage2-facts"], "PASS WITH GAPS (%s)" % words)
            self.assertEqual(set(found[name].split()[0] for name in ("F6", "F15")), {"PASS", "GAP"} if len(change) == 1 else {"GAP"})
        for change in (dict(f6=no_drag(dropped=0, found=0)), dict(f6=no_drag(slow_found=3)), dict(f6=no_drag(slow_dropped=0)),
                       dict(f6=no_drag(posted=0)), dict(f6=no_drag(entered=20)), dict(f6=no_drag(entered=20, let_go=[9] * 20)), dict(f6=no_drag(let_go=[9])),
                       dict(f15=never_began("popup", tried=["script"])), dict(f15=never_began("popup", call=False)),
                       dict(f15=dict(never_began("popup"), status="incomplete", reason="timeout")),
                       dict(f6=dict(no_drag(), status="incomplete", reason="timeout")), dict(f15=never_began("popup"), f9=None)):
            self.assertEqual(self.kind(self.judge(lines(reports(**change))), "stage2-facts"), "INCOMPLETE", change)
        found = self.judge(lines(reports(f6=no_drag(), **changed("p6", "scheme/cookie", "failed"))))
        self.assertEqual(found["stage2-facts"], "FAIL P6 (stops Task 17); gaps: F6: no drag arrived")
        self.assertEqual(self.kind(self.judge(lines(reports(f6=no_drag(found=9)))), "F6"), "FAIL")

    def test_drags_that_entered_and_were_not_dropped_have_a_reason_of_their_own(self):
        found = self.judge(lines(reports(f6=no_drag(entered=20, let_go=[9] * 3))))
        self.assertEqual(found["F6"].split("; ")[0], "INCOMPLETE 20 drags entered the view, 3 were let go on it, and the page saw none dropped")
        self.assertNotIn("no drag arrived", found["F6"])

    def test_the_times_of_the_drops_are_only_told(self):
        for times, words in (([1] * 49 + [101, 102, 7], "50 of 52 let go within 100 ms of entering, the slowest after 102"),
                             ([900] * 52, "0 of 52 let go within 100 ms of entering, the slowest after 900")):
            found = self.judge(lines(reports(**changed("f6", "drops/entered_to_drop_ms", times))))
            self.assertEqual((self.kind(found, "F6"), found["stage2-facts"]), ("PASS", "PASS"))
            self.assertIn(words, found["F6"])

    def test_the_gaps_allowed_are_those_the_log_ran_with(self):
        fewer = {"F6": ["no drag arrived"], "F15": ["popup never began"]}
        for change, kind in ((dict(f15=never_began("popup")), "PASS"), (dict(f15=never_began("fullscreen")), "INCOMPLETE")):
            found = self.judge(lines(reports(**change), gaps=fewer))
            self.assertEqual(self.kind(found, "stage2-facts"), kind)
            self.assertEqual(found["allowed gaps"], "PASS as the log lists them, which is not the list beside this verifier")
        self.assertEqual(self.judge(lines(reports()))["allowed gaps"], "PASS")

    def test_a_gap_that_only_the_logs_list_allows_is_incomplete(self):
        kept, rows.GAPS = rows.GAPS, {"F6": ["no drag arrived"]}
        try:
            found = self.judge(lines(reports(f15=never_began("popup"), f6=no_drag()), gaps=kept))
            self.assertEqual((self.kind(found, "F6"), self.kind(found, "F15"), found["stage2-facts"]), ("GAP", "INCOMPLETE", "INCOMPLETE F15"))
            self.assertIn("popup never began, which only the log's list allows", found["F15"])
        finally:
            rows.GAPS = kept

    def test_a_log_without_one_whole_list_of_gaps_is_incomplete(self):
        whole = lines(reports(f6=no_drag()))
        at = [n for n, line in enumerate(whole) if line.startswith(rows.GAPS_MARK)][0]
        for said in (whole[:at] + whole[at + 1:], whole[:at] + [whole[at][:-5]] + whole[at + 1:], whole + [whole[at]],
                     whole[:at] + [rows.GAPS_MARK + "[]|"] + whole[at + 1:], whole[:at] + [rows.GAPS_MARK + '{"F6": "no drag arrived"}|'] + whole[at + 1:]):
            found = self.judge(said)
            self.assertEqual([self.kind(found, name) for name in ("allowed gaps", "F6", "stage2-facts")], ["INCOMPLETE"] * 3)

    def test_a_line_for_each_row_comes_just_before_the_last(self):
        log = os.path.join(self.dir, "rows")
        with open(log, "w") as out:
            out.write("\n".join(lines(reports(f9=None, f6=no_drag(), **changed("p5", "crossing/accepted", 1)))) + "\n")
        kinds = {"P5": "FAIL", "F9": "INCOMPLETE", "F6": "GAP"}
        self.assertEqual(self.run_it(log)[1].splitlines()[-1 - len(rows.ROWS):-1],
                         ["  row %s (%s): %s" % (row.name, row.what, kinds.get(row.name, "PASS")) for row in rows.ROWS])

    def test_every_run_has_a_control_and_what_can_fail_does(self):
        self.assertEqual(set(name for name, _, _ in UNCONTROLLED) | {"p1-after"}, set(name for name, _, _ in rows.RUNS))
        self.assertEqual(set(rows.row_of(name).name for name, _, _ in WRONG),
                         set(row.name for row in rows.ROWS) - {"F2", "F8", "F10", "F15"})

    def test_what_is_only_recorded_passes_and_is_told(self):
        for name, path, value, words in (
                ("f2", "closing/navigate-other/unload", cell(post="never"), "never arrive: navigate-other unload"),
                ("f2", "closing/reload/unload", cell(sent=False), "no sign of: reload unload"),
                ("f14", "raw_back/euc_jp", "changed", "back to a euc_jp page changed"), ("f1", "loads", {"Cphg": 100}, "one order of the worlds"),
                ("p5", "twins/told_by_asking", False, "asking its frame does not"), ("p5", "twins/replay_accepted", False, "is refused"),
                ("f5", "early/zoom", "webFrame: no answer", "the zoom gave webFrame: no answer"),
                ("f5", "early/css", "the page does not allow the style", "insertCSS gave the page does not allow the style"),
                ("f5", "early/style", ["rgb(1, 2, 3)", "7px"], "wins over an equal one of the page's"),
                ("f5", "early/style", ["rgb(4, 5, 6)", "0px"], "insertCSS gave ok, and its style is not there"),
                ("f6", "file_time/file", 1798300000100, "a dropped File has the present time"),
                ("f6", "file_time/stat", 1000000000789, "a dropped File has its file's time cut to the second"),
                ("f13", "document_open/same_window", False, "in another window"),
                ("f1", "crossed/restored", 0, "2 from another site, 0 of them in another web process"),
                ("p1-clear", "found/persist:one/credentials", "a/persist:one", "not cleared by the public call, so clearCredentials stays partial"),
                ("p1-after", "found/persist:one/credentials", "a/persist:one", "there after a relaunch, though their store was cleared"),
                ("f2", "closing/reload/pagehide", cell(post="after"), "after the next commit: reload pagehide"),
                ("f5", "blank/scripts_ran", True, "runs a script"), ("f8", "back/persisted", False, "not kept"), ("f9", "page", "ran", "eval ran in the page"),
                ("f10", "fetch", "read", "fetch of another file read"), ("f10", "image", "failed", "another image failed"),
                ("f11", "progress/main_thread", True, "on the main thread"), ("f13", "document_open/injected_again", False, "not injected again"),
                ("f15", "fullscreen/after_call", False, "ended by it: fullscreen"), ("f12", "notifications", "absent", "notifications absent"),
                ("f12", "no_handler", "prompted", "WebKit asks the person itself"),
                ("p1-again", "found/default/credentials", "a/default", "credentials last past a relaunch")):
            found = self.judge(lines(reports(**changed(name, path, value))))
            row = rows.row_of(name).name
            self.assertEqual((self.kind(found, row), found["stage2-facts"]), ("PASS", "PASS"), found[row])
            self.assertIn(words, found[row])

    def test_a_store_not_cleared_and_one_that_is_shared_have_other_words(self):
        found = self.judge(lines(reports(**changed("p1-clear", "found/persist:one/cookie", "a/persist:one"))))
        self.assertIn("was not cleared", found["P1"])
        self.assertIn("credentials cleared by the public call", self.judge(lines(reports()))["P1"])
        found = self.judge(lines(reports(**changed("p1-clear", "found/persist:one/credentials", "a/persist:two"))))
        self.assertIn("is a/persist:two's", found["P1"])

    def f1(self, loads, restored, **started):
        """F1's report with these orders, and with what is said of the worlds' marks changed."""
        checks = copy.deepcopy(GOOD["f1"])
        checks["loads"], checks["restored"]["orders"] = loads, restored
        checks["started"].update(started)
        return dict(f1=report("f1", checks))

    def test_a_script_that_did_not_start_is_no_answer_of_webkits(self):
        silent = dict((name, dict(GOOD["f14"].get(name), to_host=False, to_page=False)) for name in ("utf8", "shift_jis", "euc_jp"))
        childless = {"opener_bridge": True, "own_bridge": False, "own_secret": False, "opener": True}
        none = dict(STARTED, preload=False, private=False)
        preload, private = "the preload's script did not start", "the private script did not start"
        for change, row, words in (
                (self.f1({"Cg": 100}, {"C": 12}, preload=False, private=False), "F1", (preload, private)),
                (self.f1({"Chg": 100}, {"Ch": 12}, preload=False), "F1", (preload,)),
                (self.f1({"Cpg": 100}, {"Cp": 12}, private=False), "F1", (private,)),
                (self.f1({"Cg": 100}, {"C": 12}, preload="no answer", private=False), "F1", ("the preload's page did not say whether its script started", private)),
                # they claimed, and threw before they listened for pageshow
                (self.f1({"Cphg": 100}, {"C": 12}, preload=False, private=False), "F1", (preload, private)),
                (self.f1({"Cphg": 100}, {"Ch": 12}, preload=False), "F1", (preload,)),
                (dict(f5=report("f5", dict(GOOD["f5"], child=dict.fromkeys(childless, False)))), "F5", ("the opener has no bridge",)),
                # and so did the opener's, whose second run then gave it a bridge
                (dict(f5=report("f5", dict(GOOD["f5"], started=none, child=childless))), "F5", (preload, private)),
                (dict(f14=report("f14", dict(GOOD["f14"], **silent))), "F14", ("in a UTF-8 page",)),
                (dict(f14=report("f14", dict(GOOD["f14"], started=none, shift_jis=silent["shift_jis"]))), "F14", (preload, private))):
            found = self.judge(lines(reports(**change)))
            self.assertEqual((self.kind(found, row), found["stage2-facts"]), ("INCOMPLETE", "INCOMPLETE " + row), found[row])
            for said in words:
                self.assertIn(said, found[row])

    def test_a_script_that_started_and_did_not_claim_is_an_answer(self):
        for change in (self.f1({"Cg": 100}, {"C": 12}), self.f1({"Chg": 100}, {"Ch": 12}), self.f1({"Cpg": 100}, {"Cp": 12}),
                       self.f1({"Cphg": 50, "Chg": 50}, {"Cph": 12}), self.f1({"Cphg": 100}, {"C": 12}), self.f1({"Cphg": 100}, {"Ch": 12}),
                       # and what the world that did start did is judged beside one that did not
                       self.f1({"hCg": 100}, {"Ch": 12}, preload=False), self.f1({"Cphg": 100}, {"C": 12}, preload=False)):
            self.assertEqual(self.kind(self.judge(lines(reports(**change))), "F1"), "FAIL", change)
        self.assertIn("the preload's script started, and no claim of it reached the host", self.judge(lines(reports(**self.f1({"Chg": 100}, {"Ch": 12}))))["F1"])

    def test_what_was_asked_at_document_start_and_not_heard(self):
        found = self.judge(lines(reports(**changed("f5", "early", dict.fromkeys(("root", "zoom", "css", "style"))))))
        self.assertEqual(self.kind(found, "F5"), "PASS")
        self.assertTrue(found["F5"].endswith("what a preload asked at document start was not heard"), found["F5"])

    def test_no_page_kept_across_sites_does_not_stop_the_claim(self):
        checks = copy.deepcopy(GOOD["f1"])
        checks.update(restored={"orders": {"Cph": 10}, "same_site": 10, "cross_site": 0}, crossed={"loads": 18, "restored": 0})
        found = self.judge(lines(reports(f1=report("f1", checks))))
        self.assertEqual(found["stage2-facts"], "PASS")
        self.assertIn("0 from another site", found["F1"])

    def test_what_the_twins_did_not_answer_is_named_and_the_rest_is_told(self):
        found = self.judge(lines(reports(**changed("p5", "twins/scripts_own", "no answer"))))
        self.assertEqual(self.kind(found, "P5"), "INCOMPLETE")
        self.assertIn("two alike frames: no answer to scripts_own", found["P5"])
        self.assertIn("asking its frame tells", found["P5"])
        self.assertNotIn("seen in the other", found["P5"])

    def test_no_window_is_not_blamed_for_what_a_window_lacks_too(self):
        both = report("f4")
        for how in ("windowless", "windowed"):
            both["checks"][how]["pdf"] = False
        self.assertEqual(self.kind(self.judge(lines(reports(f4=both))), "F4"), "INCOMPLETE")

    def test_the_end_says_what_a_failure_stops(self):
        found = self.judge(lines(reports(**changed("f3", "pairs/first_wrong", 7))))
        self.assertEqual(found["stage2-facts"], "FAIL F3 (stops the design)")
        found = self.judge(lines(reports(p6=None, **changed("f16", "sandboxed/claim", "answered"))))
        self.assertEqual(found["stage2-facts"], "FAIL F16 (stops the bridge); incomplete: P6")

    def test_a_kind_of_storage_has_a_line_of_its_own(self):
        log = os.path.join(self.dir, "kinds")
        with open(log, "w") as out:
            out.write("\n".join(lines(reports(**changed("p1-again", "found/default/caches", "absent")))) + "\n")
        said = [line.split(": ")[:2] for line in self.run_it(log)[1].splitlines() if line.startswith("  P1 ")]
        self.assertEqual([(name.split()[1], words.split()[0]) for name, words in said], [(kind, "FAIL" if kind == "caches" else "PASS") for kind in KINDS])


if __name__ == "__main__":
    unittest.main()
