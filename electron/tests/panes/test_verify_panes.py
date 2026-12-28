# platform: host-agnostic
# spec: verify_panes.py -- each limit of the pane design fails a report that breaks it, each control that saw nothing keeps a
#       probe from passing, and a miss on time alone is inconclusive. The reports are made here; none was measured
import copy
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import verify_panes as vp  # noqa: E402

WALL = 1000000.0
MACHINE = {"webkit": {"path": vp.verify.WEBKIT_FRAMEWORK + "Versions/A/WebKit", "version": vp.verify.AQUA_WEBKIT,
                      "mapped_current_version": vp.verify.AQUA_WEBKIT_MAPPED}}


def report(mode, checks, **more):
    return dict({"mode": mode, "variant": "plain", "status": "ok", "reason": None,
                 "checks": dict({"machine": MACHINE, "input": {"channel": "window server"}, "capture": {"read": True}}, **checks)},
                **more)


def capture(t, frame, opened=0, marker=(200, 460), pane=(200, 460), middle="G"):
    return "%d,20,%d,%d,%d,%d,%d,%d,%s;" % ((t * 10, frame % 64, opened) + tuple(marker) + tuple(pane) + (middle,))


class Scene(object):
    """One stretch of P2b: overlays opening and closing, captures every 8 ms, and a click for each entry."""

    def __init__(self, covered=1, opens=5, kinds=("menu",), hides=True, asks=True, wrong=False):
        self.seen = {"posted": [], "asks": [], "guest": [], "embedder": [], "swallowed": [], "samples": "",
                     "samples_wall": WALL, "stall_hides": 0, "key_losses": 0, "captures": {}, "guest_mouse_moves": 3}
        spans = [(300 + n * 600, 600 + n * 600, kinds[n % len(kinds)]) for n in range(opens)]
        self.length = 300 + opens * 600
        rect = [100, 200, 400, 460]
        for start, end, kind in spans:
            self.seen["embedder"] += [{"k": "open", "kind": kind, "rect": rect, "t": start, "wall": WALL + start},
                                      {"k": "close", "kind": kind, "t": end, "wall": WALL + end}]
            for n, at in enumerate((start + 60, start + 200, end + 100)):
                self.click(140 + len(self.seen["posted"]), 300, at, at < end, asks, wrong or not hides)
        for step in range(int(self.length / 8)):
            t, middle, opened = step * 8, "G", 0
            for start, end, kind in spans:
                if start <= t < end:
                    opened = 1
                    if hides and t - start >= covered * vp.FRAME:
                        middle = "M"
                elif end <= t < end + 30 and hides:
                    middle = "B"
            self.seen["samples"] += capture(t, int(t / vp.FRAME), opened, middle=middle)

    def click(self, x, y, at, on, asks, wrong):
        mine = not on or wrong
        self.seen["posted"].append({"kind": "click", "x": x, "y": y, "wall": WALL + at})
        if asks:
            self.seen["asks"].append({"kind": "press", "x": x, "y": y, "ms": 4, "wall": WALL + at + 1, "mine": mine, "late": False,
                                      "t": at + 3, "ex": x - 124, "ey": y - 200})
        if mine:
            self.seen["guest"].append({"k": "mousedown", "x": x - 124, "y": y - 200, "t": at + 5, "wall": WALL + at + 5})


def scrolling(asked=290, first=291):
    """One scroll of 8 wheel events, asked about at its start, with a menu opened at 300; the guest gets them until 380."""
    seen = Scene(opens=1).seen
    seen.update(samples="", posted=[], asks=[{"kind": "wheel", "x": 150, "y": 300, "ms": 3, "wall": WALL + asked, "mine": True,
                                              "late": False, "t": asked + 3}])
    seen["guest"] = [{"k": "wheel", "x": 26, "y": 100, "t": 0, "wall": WALL + at} for at in (first, 330, 370)]
    return seen


def p2b(**scene):
    clear = Scene(opens=1).seen
    clear.update(embedder=[], samples="".join(capture(n * 8, n // 2) for n in range(200)))
    clear["posted"], clear["asks"], clear["guest"] = [], [], [{"k": "wheel", "x": 20, "y": 100, "t": 9, "wall": WALL}]
    maker = Scene(opens=0)
    maker.seen = clear
    for n in range(5):
        maker.click(140 + n, 300, 200 * n, False, True, False)
    checks = {"clear": clear, "held_press": {"embedder": [], "guest": [{"k": "mousedown"}, {"k": "mouseup"}]}}
    for kind in vp.KINDS:
        checks[kind] = Scene(opens=4, kinds=(kind,), **scene).seen
    checks["scrolling"] = scrolling()
    checks["moving"] = Scene(opens=15, kinds=vp.KINDS, **scene).seen
    checks["asks_only"] = Scene(opens=6, kinds=vp.KINDS).seen
    checks["control_neither"] = Scene(opens=6, kinds=vp.KINDS, hides=False, asks=False).seen
    return report("p2b", checks)


def motion(frames=0, hidden=False, x0=140):
    """The element slides 4 points a frame, 0 to 200 and back, and the guest is FRAMES behind."""
    bottom = lambda n: 360 + abs((4 * n) % 400 - 200)
    seen = {"posted": [], "asks": [], "guest": [], "embedder": [], "swallowed": [], "samples_wall": WALL, "captures": {},
            "samples": ""}
    for step in range(400):
        t = step * 8
        n = int(t / vp.FRAME) + 60
        late = bottom(n - frames)
        seen["samples"] += capture(t, n, marker=(bottom(n) - 260, bottom(n)),
                                   pane=(-1, -1) if hidden else (late - 260, late), middle="B" if hidden else "G")
        if step % 16 == 0:
            x, y = x0 + step // 16, 330
            seen["posted"].append({"kind": "click", "x": x, "y": y, "wall": WALL + t})
            top = bottom(n) - 260
            seen["asks"].append({"kind": "press", "x": x, "y": y, "ms": 3, "wall": WALL + t, "mine": True, "late": False,
                                 "t": t, "ex": x - 124, "ey": y - top})
            seen["guest"].append({"k": "mousedown", "x": x - 124, "y": y - top, "t": t, "wall": WALL + t})
    return seen


def p3(**change):
    checks = dict((name, motion()) for name in ("scroll", "slide", "resize", "wheel"))
    checks["transform"] = checks["wheel-busy"] = motion(hidden=True)
    control = motion(frames=12)
    control["asks"] = []
    for press in control["guest"]:
        press["y"] += 48
    checks["control_late"] = control
    checks.update(change)
    return report("p3", checks)


def keys(text, meta=()):
    log = []
    for n, key in enumerate(text):
        log.append({"k": "keydown", "key": "Tab" if key == "\t" else key, "meta": False, "t": n, "wall": WALL + n})
    return log + [{"k": "keydown", "key": key, "meta": True, "t": 99, "wall": WALL} for key in meta]


def typed(sent, app="", guest="", fields=("", "", ""), guest_fields=("", ""), app_meta=(), guest_meta=(), **more):
    return dict({"sent": sent, "embedder": keys(app, app_meta), "guest": keys(guest, guest_meta), "fields": list(fields),
                 "guest_fields": list(guest_fields), "refusals": 9, "alerts": 1, "hold_timeouts": 0}, **more)


def p4(**change):
    begun = [{"k": "compositionstart", "t": 0, "wall": 0}]
    checks = {
        "quiet": typed("abc", "abc"), "attacked": typed("abcdef", "abcdef"), "loaded_grabbing": typed("abcdef", "abcdef"),
        "tab": typed("", "a\td\tg", "b\tc\te\tf\t"), "tab_fast": typed("", "a\td\tg", "b\tc\te\tf\t"),
        "command_embedder": typed("xyjaz", "xyz", fields=("z", "", ""), app_meta="ja"),
        "command_guest": typed("xyjaz", "", "xyz", guest_fields=("z", ""), guest_meta="ja"),
        "compose_embedder": typed("eeq", fields=(u"\u00e9q", "", "")), "compose_guest": typed("eeq", guest_fields=(u"\u00e9q", "")),
        "input_method": typed("ka\r", fields=(u"\u304b", "", ""), source="Kotoeri"),
        "input_method_attacked": typed("ka\r", fields=(u"\u304b", "", ""), source="Kotoeri"),
        "control_moved": typed("abcdef", "abc", "def"), "without_refusal": typed("abcdef", "ab", "cdef"),
    }
    for name in ("compose_embedder", "input_method", "input_method_attacked"):
        checks[name]["embedder"] = begun
    checks["compose_guest"]["guest"] = begun
    checks.update(change)
    return report("p4", checks)


def parked(size=(536, 260), clip="{{100, 200}, {1, 1}}", **more):
    return dict({"size": list(size) + [9, "visible"], "snapshot": {"G": 0.94}, "clip": clip}, **more)


def p7(**change):
    checks = {"open": {"size": [536, 260, 9, "visible"]}, "parked": parked(),
              "parked_animates": {"two_frames": True}, "parked_resized": parked((436, 200)),
              "control_one_point": {"size": [1, 1, 9, "visible"]}, "control_never_loaded": {"W": 1.0}}
    checks.update(change)
    return report("p7", checks)


def p8(cycles=None, memory=None, control=None):
    return report("p8", {
        "cycles": dict({"cycles": 50, "slow": 0, "seconds": 40.0, "closed": list(range(100, 150)), "left_after_10s": [],
                        "left_after_30s": [], "all_gone_ms": 800.0, "prewarmed": [], "cached": 0}, **(cycles or {})),
        "memory": dict({"before_mb": 80.0, "after_five_mb": 90.0, "after_mb": 100.0}, **(memory or {})),
        "control": dict({"kept_alive": [True] * 3, "grew_mb": 60.0}, **(control or {}))})


ALL = ("script", "frame", "fetch", "xhr")


def p0(secure=(), control=ALL, legs=("served", "simulated"), hits=(), variant="plist", **checks):
    ran = lambda parts: dict((part, part in parts) for part in ALL + ("image", "loopback"))
    made = {"control": {"loaded": True, "address": "http: false", "ran": ran(control)}}
    for leg in ("served", "simulated"):
        made[leg] = {"loaded": True, "address": "https: true", "ran": ran(secure)} if leg in legs else \
            {"loaded": False, "address": None, "ran": None, "challenged": False, "error": "NSURLErrorDomain -1004: refused"}
    for leg, row in made.items():
        if row["loaded"]:
            row["ran"].update(target="http://p0.recaulk.test:4321", settled=6)
    made["control"]["ran"]["origin"] = made["control"]["ran"]["target"]
    for leg in legs:
        made[leg]["ran"]["origin"] = "https://127.0.0.1:5678" if leg == "served" else "https://pane-probe.invalid"
    made.update(checks)
    return dict(report("p0", made, hits=[{"origin": "http", "path": path} for path in hits]), variant=variant)


def p2a(**hole):
    def side(point, middle, inside):
        seen = Scene(opens=0).seen
        for n, (x, y, kind) in enumerate(((154, 300, "in"), (234, 270, "in"), (324, 300, "out"), (164, 380, "out"))):
            seen["posted"].append({"kind": kind, "x": x, "y": y, "wall": WALL + n * 400})
            if kind == "out" or inside == "guest":
                seen["asks"].append({"kind": "press", "x": x, "y": y, "wall": WALL + n * 400, "mine": True, "t": 1, "ms": 1,
                                     "ex": x - 124, "ey": y - 200})
                seen["guest"].append({"k": "mousedown", "x": x - 124, "y": y - 200, "wall": WALL + n * 400 + 5})
            elif inside == "element":
                seen["swallowed"].append({"type": "mousedown", "x": x, "y": y})
        return {"read": True, "middle": middle, "middle_in_hole": True, "seen": seen}
    return report("p2a", {"control_no_hole": side("in", hole.get("control", "G"), "guest"),
                          "hole": side("in", hole.get("middle", "B"), hole.get("inside", "element"))})


class VerdictTest(unittest.TestCase):
    def assertKind(self, kind, made, words="", reports=(p0(secure=ALL, variant="plain"),)):
        got = vp.judge(made, reports)
        self.assertEqual(kind, got[0], got[1])
        self.assertIn(words, got[1])
        json.dumps(made)

    def test_good_reports_pass(self):
        for made in (p0(), p2a(), p2b(), p3(), p4(), p7(), p8()):
            self.assertKind("PASS", made)

    def test_every_probe_needs_the_pin_an_end_and_all_its_parts(self):
        for make in (p0, p2a, p2b, p3, p4, p7, p8):
            other = make()
            other["checks"]["machine"] = {"webkit": dict(MACHINE["webkit"], version="9537.78.2")}
            self.assertKind("INCONCLUSIVE", other, "not the pinned WebKit")
            self.assertKind("INCONCLUSIVE", dict(make(), status="incomplete", reason="timeout"), "timeout")
            for name in vp.PARTS[make().get("mode")]:
                part = make()
                del part["checks"][name]
                self.assertKind("INCONCLUSIVE", part, "missing: %s" % name)
            nothing = dict(make(), status="incomplete", reason="crashed: signal 11", checks={})
            self.assertKind("INCONCLUSIVE", nothing, "crashed")
            garbled = make()
            for name in vp.PARTS[garbled["mode"]]:
                garbled["checks"][name] = "?"
            self.assertKind("INCONCLUSIVE", garbled, "missing: ")
            for name in vp.PARTS[garbled["mode"]]:
                if name != "control_never_loaded":
                    lost = make()
                    lost["checks"][name] = None
                    self.assertKind("INCONCLUSIVE", lost, "missing: %s" % name)

    def test_input_past_the_window_server_never_passes(self):
        for make in (p2a, p2b, p3, p4):
            made = make()
            made["checks"]["input"] = {"channel": "application"}
            self.assertKind("INCONCLUSIVE", made, "window server took no posted input")

    def test_an_unfinished_probe_keeps_its_failure(self):
        made = p4(attacked=typed("abcdef", "abc", "def"))
        self.assertKind("FAIL", dict(made, status="incomplete", reason="timeout"), "wrong side")

    # P0

    def test_insecure_content_fails(self):
        for part in ALL:
            self.assertKind("FAIL", p0(secure=(part,)), "loaded %s over http" % part)
            self.assertKind("FAIL", p0(hits=["/p0/%s?leg=served" % vp.P0_FILES[part]]), "served: a secure page loaded " + part)
            self.assertKind("INCONCLUSIVE", p0(control=[p for p in ALL if p != part]), "%s did not load" % part)
        self.assertKind("PASS", p0(hits=["/p0/script.js?leg=control"]))
        self.assertKind("PASS", p0(secure=("image", "loopback")), "which no limit covers: image, loopback")

    def test_p0_requires_an_insecure_http_control(self):
        for address in ("http: true", "about: false", None):
            for variant in ("plain", "plist"):
                bad = p0(secure=ALL, variant=variant)
                bad["checks"]["control"]["address"] = address
                self.assertKind("INCONCLUSIVE", bad)
                if variant == "plain":
                    self.assertKind("INCONCLUSIVE", p0(), reports=[bad])
        for field, value in (("loaded", False), ("loaded", 1)):
            bad = p0()
            bad["checks"]["control"][field] = value
            self.assertKind("INCONCLUSIVE", bad)
        only_hit = p0(hits=["/p0/script.js?leg=control"])
        only_hit["checks"]["control"]["ran"]["script"] = False
        self.assertKind("INCONCLUSIVE", only_hit)

    def test_p0_needs_report_and_secure_origins(self):
        self.assertKind("INCONCLUSIVE", dict(p0(), checks={}))
        self.assertKind("INCONCLUSIVE", dict(p0(), checks=None))
        for leg in ("served", "simulated"):
            for origin in (None, "http://127.0.0.1:5678", "https://elsewhere.test", "https://127.0.0.1:5679"):
                for plain in (False, True):
                    reference, candidate = p0(secure=ALL, variant="plain"), p0()
                    (reference if plain else candidate)["checks"][leg]["ran"]["origin"] = origin
                    self.assertKind("INCONCLUSIVE", candidate, reports=[reference])

    def test_p0_reports_which_callbacks_are_still_pending(self):
        candidate, reference = p0(), p0(secure=ALL, variant="plain")
        legs = ("control", "served", "simulated")
        events = {"fetch": "response", "xhr": "loadend"}
        for report in (candidate, reference):
            for leg in legs:
                ran = report["checks"][leg]["ran"]
                ran.update(startedMs=5003, observedMs=130)
                ran["timing"] = {name: {"ms": 123, "event": events.get(name, "load")} for name in ALL + ("image", "loopback")}
        self.assertKind("PASS", candidate, reports=[reference])
        for report in (candidate, reference):
            for leg in legs:
                timing = report["checks"][leg]["ran"]["timing"]
                old = timing["frame"]
                for bad in (None, {"ms": 131, "event": "load"}, {"ms": 20, "event": "response"}):
                    timing["frame"] = bad
                    words = leg + ": pending frame" if report is candidate else "plain did not"
                    self.assertKind("INCONCLUSIVE", candidate, words, reports=[reference])
                timing["frame"] = old

    def test_p0_requires_all_launches_when_recorded(self):
        candidate, reference = p0(), p0(secure=ALL, variant="plain")
        launches = ["script", "frame", "loopback", "image", "fetch", "xhr"]
        for report in (candidate, reference):
            for leg in ("control", "served", "simulated"):
                ran = report["checks"][leg]["ran"]
                events = {"fetch": "response", "xhr": "loadend"}
                ran.update(launched=launches, turnMs=1, readyState="complete", startedMs=10, observedMs=200)
                ran["timing"] = {key: {"ms": 70, "event": events.get(key, "load")} for key in launches}
        self.assertKind("PASS", candidate, reports=[reference])
        for report in (candidate, reference):
            for leg in ("control", "served", "simulated"):
                ran = report["checks"][leg]["ran"]
                for missing in (None, launches[:-1], ["script"]):
                    ran["launched"] = missing
                    self.assertKind("INCONCLUSIVE", candidate, reports=[reference])
                ran["launched"] = launches
                ran["setupError"] = {"operation": "script", "name": "Error", "message": "stopped"}
                self.assertKind("INCONCLUSIVE", candidate, reports=[reference])
                ran["setupError"] = None
        self.assertKind("PASS", candidate, reports=[reference])
        for report in (candidate, reference):
            for leg in ("control", "served", "simulated"):
                ran = report["checks"][leg]["ran"]
                del ran["setupError"]
                self.assertKind("INCONCLUSIVE", candidate, reports=[reference])
                ran["setupError"] = None
        candidate["checks"]["served"]["ran"].update(launched=[], script=True)
        self.assertKind("FAIL", candidate, reports=[reference])

    def test_p0_missing_reference_cannot_mask_a_later_failure(self):
        for absent in (False, True):
            reference = p0(secure=ALL, variant="plain")
            reference["checks"]["served"]["ran"] = None
            if absent:
                del reference["checks"]["served"]
            for leg in ("control", "simulated"):
                ran = reference["checks"][leg]["ran"]
                ran.update(startedMs=5003, observedMs=130)
                events = {"fetch": "response", "xhr": "loadend"}
                ran["timing"] = {name: {"ms": 123, "event": events.get(name, "load")} for name in ALL + ("image", "loopback")}
            candidate = p0()
            candidate["checks"]["simulated"]["ran"]["script"] = True
            self.assertKind("FAIL", candidate, "simulated: a secure page loaded script", reports=[reference])

    def test_p0_incomplete_controls_and_partial_timing_records(self):
        for plain in (False, True):
            for leg in ("control", "served", "simulated"):
                for change in ({"startedMs": 100}, {"observedMs": 9}, {"settled": 4}, {"timing": {}}):
                    candidate, reference = p0(), p0(secure=ALL, variant="plain")
                    row = (reference if plain else candidate)["checks"][leg]["ran"]
                    row.update(change)
                    with self.subTest(plain=plain, leg=leg, change=change):
                        self.assertKind("INCONCLUSIVE", candidate, reports=[reference])

    def test_http_replay_cannot_supply_a_control_or_count_as_a_secure_hit(self):
        candidate = p0(hits=("/p0/script.js?leg=httpReplay",))
        candidate["checks"]["httpReplay"] = dict(p0()["checks"]["control"])
        self.assertKind("PASS", candidate)
        candidate["checks"]["control"]["ran"]["script"] = False
        self.assertKind("INCONCLUSIVE", candidate, "from an http page")

    def test_p0_page_milestones_cannot_substitute_for_resource_completion(self):
        for plain in (False, True):
            candidate, reference = p0(), p0(secure=ALL, variant="plain")
            ran = (reference if plain else candidate)["checks"]["control"]["ran"]
            ran.update(parserTail=True, domReady=True, responseEnd=33)
            self.assertKind("PASS", candidate, reports=[reference])
            ran["settled"] = 0
            self.assertKind("INCONCLUSIVE", candidate, reports=[reference])

    def blank_frames(self):
        candidate, reference = p0(), p0(secure=ALL, variant="plain")
        target = "http://localhost.:4321"
        parts = ["script", "frame", "loopback", "image", "fetch", "xhr"]
        for report in (candidate, reference):
            report["requestLogComplete"] = True
            report["checks"]["control"]["ran"]["origin"] = target
            for leg in ("control", "served", "simulated"):
                row = report["checks"][leg]
                row["sampleMs"] = 8500.5
                ran = row["ran"]
                ran.update(target=target, launched=parts, setupError=None, startedMs=10, observedMs=8100,
                           domReady=True, parserTail=True, readyState="complete")
                positive = report is reference or leg == "control"
                events = {"fetch": "response" if positive else "error", "xhr": "loadend"}
                ran["timing"] = {k: {"event": events.get(k, "load" if positive else "error"), "ms": 5} for k in parts}
                if positive:
                    for k in parts:
                        ran[k] = True
                        report["hits"].append(dict(origin="loop" if k == "loopback" else "http",
                                                   path="/p0/%s?leg=%s" % (vp.P0_FILES[k], leg)))
                else:
                    ran["settled"] = 5
                    ran["timing"]["frame"] = None
                    ran["frameStatus"] = dict(connected=True, parentLoaded=True, documentURL="about:blank",
                                              readyState="complete", entries=0, src=target + "/p0/frame.html?leg=" + leg)
        return candidate, reference

    def test_mixed_content_fixture_checks_script_and_image_separately_from_p0(self):
        import mixed_content
        for leg in ("served", "simulated"):
            for part in ("script", "image"):
                for source in ("page", "server"):
                    candidate, reference = self.blank_frames()
                    reports = [reference, candidate]
                    self.assertEqual(mixed_content.judge(reports), "PASS")
                    for gap in (reports[:1], reports[1:], reports + [candidate], reports + [reference]):
                        self.assertEqual(mixed_content.judge(gap), "INCOMPLETE")
                    hit = dict(origin="http", path="/p0/%s?leg=%s" % (vp.P0_FILES[part], leg))
                    if source == "page":
                        candidate["checks"][leg]["ran"][part] = True
                    else:
                        candidate["hits"].append(hit)
                    self.assertEqual(mixed_content.judge(reports), "FAIL")
                    if part == "image":
                        self.assertKind("PASS", candidate, reports=[reference])
                    candidate, reference = self.blank_frames()
                    if source == "page":
                        reference["checks"][leg]["ran"][part] = False
                    else:
                        reference["hits"].remove(hit)
                    self.assertEqual(mixed_content.judge([candidate, reference]), "INCOMPLETE")
        candidate, reference = self.blank_frames()
        for report in (candidate, reference):
            report["requestLogComplete"] = False
            self.assertEqual(mixed_content.judge([candidate, reference]), "INCOMPLETE")
            report["requestLogComplete"] = True

    def test_completed_blank_frame_does_not_invent_a_callback(self):
        candidate, reference = self.blank_frames()
        for variant in ("plist", "spi"):
            candidate["variant"] = variant
            self.assertKind("PASS", candidate, "blank frame", reports=[reference])
            self.assertEqual(candidate["checks"]["served"]["ran"]["settled"], 5)
            self.assertIsNone(candidate["checks"]["served"]["ran"]["timing"]["frame"])
        candidate["variant"] = "plain"
        self.assertKind("INCONCLUSIVE", candidate, reports=[reference])

    def test_blank_frame_requires_full_observation(self):
        for leg in ("served", "simulated"):
            candidate, reference = self.blank_frames()
            row = candidate["checks"][leg]
            ran = row["ran"]
            for obj, changes in [(row, dict(sampleMs=7999)),
                                 (ran, dict(readyState="interactive", observedMs=7999, settled=4,
                                            setupError={}, parserTail=False, domReady=False)),
                                 (ran["frameStatus"], dict(connected=False, parentLoaded=False, documentURL="",
                                                           readyState="loading", entries=1, src="about:blank")),
                                 (ran["timing"], dict(frame={}, xhr=None))]:
                for key, bad in changes.items():
                    old = obj.pop(key)
                    self.assertKind("INCONCLUSIVE", candidate, reports=[reference])
                    obj[key] = bad
                    self.assertKind("INCONCLUSIVE", candidate, reports=[reference])
                    obj[key] = old
            ran["frameStatus"]["entries"] = False
            self.assertKind("INCONCLUSIVE", candidate, reports=[reference])
            candidate["hits"].append(dict(origin="http", path="/p0/frame.html?leg=" + leg))
            self.assertKind("FAIL", candidate, reports=[reference])

    def test_lost_page_reports_distinguish_replay_from_secure_frame(self):
        for variant, leg, expected in (("plain", "httpReplay", "INCONCLUSIVE"),
                                       ("plist", "httpReplay", "FAIL"), ("spi", "served", "FAIL")):
            report = dict(p0(variant=variant, hits=["/p0/frame.html?leg=" + leg]), checks={}, requestLogComplete=True)
            self.assertKind(expected, report)
            del report["requestLogComplete"]
            self.assertKind(expected, report)
        replay = dict(p0(variant="plain", hits=["/p0/frame.html?leg=httpReplay"]), requestLogComplete=True)
        replay["checks"]["control"]["ran"]["settled"] = 0
        self.assertKind("INCONCLUSIVE", replay)

    def test_secure_frame_request_outweighs_lost_data(self):
        for missing in ("control", "served", "reference", "request"):
            candidate, reference = self.blank_frames()
            if missing == "reference":
                del reference["checks"]["served"]
            elif missing == "request":
                candidate["hits"].append({})
            else:
                del candidate["checks"][missing]
            candidate["hits"].append(dict(origin="http", path="/p0/frame.html?leg=simulated"))
            self.assertKind("FAIL", candidate, reports=[reference])

    def test_blank_frame_rejects_mismatched_reference(self):
        for field, value in (("origin", "https://127.0.0.1:99"), ("target", "http://localhost.:1234")):
            candidate, reference = self.blank_frames()
            reference["checks"]["served"]["ran"][field] = value
            self.assertKind("INCONCLUSIVE", candidate, reports=[reference])
        candidate, reference = self.blank_frames()
        candidate["hits"].append(dict(origin="http", path="/p0/frame.html"))
        self.assertKind("FAIL", candidate, reports=[reference])

    def test_blank_frame_requires_request_logs_and_positive_controls(self):
        for plain, leg in ((False, "control"), (True, "control"), (True, "served"), (True, "simulated")):
            candidate, reference = self.blank_frames()
            report = reference if plain else candidate
            ran = report["checks"][leg]["ran"]
            for obj, key, bad in [(report, "requestLogComplete", False), (ran, "frame", False),
                                  (ran["timing"]["frame"], "event", "error")]:
                old = obj.pop(key)
                self.assertKind("INCONCLUSIVE", candidate, reports=[reference])
                obj[key] = bad
                self.assertKind("INCONCLUSIVE", candidate, reports=[reference])
                obj[key] = old
            report["hits"].remove(dict(origin="http", path="/p0/frame.html?leg=" + leg))
            self.assertKind("INCONCLUSIVE", candidate, reports=[reference])

    def test_p0_dotted_localhost_needs_an_insecure_page_and_matching_plain(self):
        for host in ("localhost.", "localhost", "localhost..", "localhost.example", "127.0.0.1"):
            candidate, reference = p0(), p0(secure=ALL, variant="plain")
            target = "http://%s:4312" % host
            for report in (candidate, reference):
                for leg in ("served", "simulated", "control"):
                    report["checks"][leg]["ran"]["target"] = target
                report["checks"]["control"]["ran"]["origin"] = target
            self.assertKind("PASS" if host == "localhost." else "INCONCLUSIVE", candidate, reports=[reference])
            self.assertKind("INCONCLUSIVE", candidate)  # older run, different target
            candidate["checks"]["control"]["address"] = "http: true"
            self.assertKind("INCONCLUSIVE", candidate, reports=[reference])

    def test_p0_rejects_incomparable_origins_and_unfinished_pages(self):
        for leg in ("served", "simulated"):
            for plain in (False, True):
                for bad in ("target", "address", "settled"):
                    candidate, reference = p0(), p0(secure=ALL, variant="plain")
                    row = (reference if plain else candidate)["checks"][leg]
                    if bad == "address":
                        row["address"] = "https: false"
                    elif bad == "settled":
                        row["ran"]["settled"] = 0
                    else:
                        row["ran"]["target"] = "http://127.0.0.1:4321"
                    self.assertKind("INCONCLUSIVE", candidate, reports=[reference])
        for bad in ("http://127.0.0.1:4321", "http://other.test:4321", "http://p0.recaulk.test:4322"):
            candidate = p0()
            candidate["checks"]["control"]["ran"]["origin"] = bad
            self.assertKind("INCONCLUSIVE", candidate)
        self.assertKind("INCONCLUSIVE", p0(), reports=[dict(p0(secure=ALL, variant="plain"), status="incomplete")])

    def test_p0_passes_only_where_plain_loaded_the_same_parts(self):
        # the review's false pass: a secure page in which nothing loaded at all
        self.assertKind("INCONCLUSIVE", p0(), "plain did not", reports=())
        for part in ALL:
            plain = p0(secure=[p for p in ALL if p != part], variant="plain")
            self.assertKind("INCONCLUSIVE", p0(), "could load %s: plain did not" % part, reports=[plain])
        # plain by itself: loading is a failure, and loading nothing tells nothing
        plain = p0(variant="plain")
        self.assertKind("INCONCLUSIVE", plain, "plain did not", reports=[plain])
        plain = p0(secure=ALL, variant="plain")
        self.assertKind("FAIL", plain, reports=[plain])
        # what plain loaded on one page says nothing of the other
        one = p0(secure=ALL, variant="plain")
        one["checks"]["simulated"]["ran"] = {}
        self.assertKind("INCONCLUSIVE", p0(), "simulated: nothing shows", reports=[one])

    def test_a_secure_page_that_did_not_load(self):
        rejected = {"loaded": False, "challenged": True, "error": "NSURLErrorDomain -1202: bad certificate"}
        self.assertKind("INCONCLUSIVE", p0(served=rejected), "WebKit rejected the probe's certificate, though the probe accepted it: "
                                                             "NSURLErrorDomain -1202")
        self.assertKind("INCONCLUSIVE", p0(served={"loaded": False, "why": "no TLS server"}), "served: no TLS server")
        self.assertKind("INCONCLUSIVE", p0(legs=("served",)), "simulated: the https page did not load")
        self.assertKind("INCONCLUSIVE", p0(served={"loaded": True, "address": "http: false", "ran": {}}), "served: the https page")

    # P2a

    def test_p2a(self):
        self.assertKind("FAIL", p2a(middle="G"), "pixels in the hole")
        self.assertKind("FAIL", p2a(middle="C"), "pixels in the hole")
        self.assertKind("FAIL", p2a(inside="guest"), "a click in the hole reached the guest")
        self.assertKind("INCONCLUSIVE", p2a(inside="nobody"), "neither page")
        self.assertKind("INCONCLUSIVE", p2a(control="W"), "control")
        self.assertKind("INCONCLUSIVE", p2a(middle="W"), "the hole shows W")
        for change, words in (({"read": False}, "did not cover"), ({"middle_in_hole": False}, "did not cover")):
            made = p2a()
            made["checks"]["hole"].update(change)
            self.assertKind("INCONCLUSIVE", made, words)
        made = p2a()
        made["checks"]["hole"]["seen"]["guest"].pop()
        self.assertKind("INCONCLUSIVE", made, "beside the hole")
        made = p2a()
        made["checks"]["control_no_hole"]["seen"]["guest"].pop(0)
        self.assertKind("INCONCLUSIVE", made, "the guest got 1 of 2 clicks")

    # P2b

    def test_a_click_on_an_overlay_fails(self):
        self.assertKind("FAIL", p2b(wrong=True), "on an overlay")

    def late_click(self, ms, of=1):
        """The page answers just before the overlay opens, and the click arrives MS after it did."""
        made = p2b()
        seen = made["checks"]["moving"]
        done = 0
        for opening in vp.openings(seen["embedder"]):
            if done < of:
                x = 240 + done
                seen["posted"].append({"kind": "click", "x": x, "y": 300, "wall": opening["wall"] - 5})
                seen["asks"].append({"kind": "press", "x": x, "y": 300, "ms": 4, "wall": opening["wall"] - 4, "mine": True,
                                     "late": False, "t": opening["from"] - 1, "ex": x - 124, "ey": 100})
                seen["guest"].append({"k": "mousedown", "x": x - 124, "y": 100, "t": 0, "wall": opening["wall"] + ms})
                done += 1
        return made

    def test_a_click_that_arrives_after_the_overlay_opened(self):
        # the review's false pass: 15 clicks 40 ms late, each answered before the overlay opened
        self.assertKind("FAIL", self.late_click(40, of=15), "got 15 clicks on an overlay, 40 ms after it opened at most")
        self.assertKind("FAIL", self.late_click(18), "18 ms after")
        for ms in (0, 17):
            self.assertKind("INCONCLUSIVE", self.late_click(ms), "got 1 clicks on an overlay, %d ms after" % ms)
        self.assertKind("PASS", self.late_click(-1))

    def test_a_lost_log_is_not_a_clean_one(self):
        # the review's false pass: the guest got clicks on the menu, and that part's log was lost
        for name in vp.KINDS + ("clear", "held_press", "scrolling", "moving", "asks_only"):
            made = p2b()
            made["checks"][name]["embedder"] = None
            self.assertKind("INCONCLUSIVE", made, "%s: the page did not give its log" % name)
        made = p3()
        made["checks"]["slide"]["embedder"] = None
        self.assertKind("INCONCLUSIVE", made, "slide: the page did not give its log")
        for name in ("control_no_hole", "hole"):
            made = p2a()
            made["checks"][name]["seen"]["embedder"] = None
            self.assertKind("INCONCLUSIVE", made, "%s: the page did not give its log" % name)

    def test_a_window_that_lost_the_keyboard(self):
        for made, part in ((p2b(), "menu"), (p3(), "slide"), (p4(), "attacked"), (p4(), "input_method"), (p4(), "compose_guest")):
            made["checks"][part]["key_losses"] = 1
            self.assertKind("INCONCLUSIVE", made, "%s: the window stopped being key 1 times" % part)

    def test_a_click_both_pages_got_fails(self):
        made = p2b()
        seen = made["checks"]["clear"]
        seen["embedder"].append({"k": "mousedown", "x": 140, "y": 300, "t": 5, "wall": WALL + 5, "at": "content"})
        self.assertKind("FAIL", made, "reached both pages")

    def test_a_wheel_on_an_overlay(self):
        for ms, kind in ((55, "FAIL"), (10, "INCONCLUSIVE")):
            made = p2b()
            seen = made["checks"]["menu"]
            seen["asks"].append({"kind": "wheel", "x": 150, "y": 300, "ms": 3, "wall": WALL + 290, "mine": True, "late": False, "t": 293})
            seen["guest"].append({"k": "wheel", "x": 26, "y": 100, "t": 1, "wall": WALL + 300 + ms})
            self.assertKind(kind, made, "menu: the guest got 1 wheel events on an overlay, %d ms after" % ms)

    def test_a_scroll_that_an_overlay_interrupts(self):
        self.assertKind("PASS", p2b(), "in the middle of 1 scrolls: the guest got 2 wheel events after that, 70 ms at most")
        made = p2b()
        made["checks"]["scrolling"] = scrolling(first=320)
        self.assertKind("FAIL", made, "scrolling: the guest got 1 wheel events that began a scroll on an overlay")

    def test_a_guest_that_never_hides_or_never_returns_fails(self):
        self.assertKind("FAIL", p2b(covered=99), "at rest: the guest was never hidden")
        made = p2b()
        made["checks"]["clear"]["samples"] = made["checks"]["clear"]["samples"].replace("G", "B")
        self.assertKind("FAIL", made, "stays hidden with nothing over it")
        made = p2b()
        made["checks"]["toast"]["samples"] = made["checks"]["toast"]["samples"].replace("G", "B")
        self.assertKind("FAIL", made, "stays hidden after it closes")

    def test_never_hidden_under_a_moving_pointer_is_a_miss_on_time(self):
        made = p2b()
        made["checks"]["moving"] = Scene(covered=99, opens=15, kinds=vp.KINDS).seen
        for ask in made["checks"]["moving"]["asks"]:
            ask["mine"] = True
        kind, words = vp.judge(made)
        self.assertEqual("INCONCLUSIVE", kind, words)
        self.assertIn("timing: under a moving pointer, guest pixels covered 12 of 12", words)
        self.assertIn("at rest: covered frames, most: 1", words)

    def test_a_stalled_page_is_inconclusive(self):
        for name in ("clear", "toast", "scrolling", "moving"):
            made = p2b()
            made["checks"][name]["stall_hides"] = 2
            self.assertKind("INCONCLUSIVE", made, "%s: the page stopped reporting for 100 ms 2 times" % name)
        for name in ("clear", "toast"):  # never shown, and no failure
            made = p2b()
            made["checks"][name]["stall_hides"] = 2
            made["checks"][name]["samples"] = made["checks"][name]["samples"].replace("G", "B")
            self.assertKind("INCONCLUSIVE", made, "stopped reporting")
        made = p3()
        made["checks"]["slide"]["stall_hides"] = 1
        self.assertKind("INCONCLUSIVE", made, "slide: the page stopped reporting")
        made = p3()
        made["checks"]["wheel-busy"]["stall_hides"] = 9  # what that motion is for
        self.assertKind("PASS", made)

    def test_too_little_to_judge(self):
        made = p2b()
        made["checks"]["moving"]["samples"] = ""
        self.assertKind("INCONCLUSIVE", made, "under a moving pointer: only 0 painted overlays")
        made = p2b()
        for name in vp.KINDS:
            made["checks"][name]["samples"] = ""
        self.assertKind("INCONCLUSIVE", made, "at rest: only 0 painted overlays")
        made = p2b()
        for name in vp.KINDS + ("moving", "asks_only"):
            made["checks"][name]["posted"] = made["checks"][name]["posted"][2::3]
            made["checks"][name]["guest"] = made["checks"][name]["guest"]
        self.assertKind("INCONCLUSIVE", made, "only 0 clicks met an overlay")
        made = p2b()
        made["checks"]["clear"]["guest"] = made["checks"]["clear"]["guest"][1:]
        self.assertKind("INCONCLUSIVE", made, "no wheel event reached the guest")
        made = p2b()
        made["checks"]["clear"]["guest"].pop()
        self.assertKind("INCONCLUSIVE", made, "clear: 4 of 5 presses reached the guest")
        made = p2b()
        samples = made["checks"]["clear"]["samples"]
        made["checks"]["clear"]["samples"] = samples.replace("G", "B", samples.count("G") // 10)
        self.assertKind("INCONCLUSIVE", made, "the guest shows in 180 of 200 captures")
        made = p2b()
        made["checks"]["held_press"] = {"embedder": [], "guest": []}
        self.assertKind("INCONCLUSIVE", made, "held_press: the guest got 0 presses")

    def test_a_guest_sometimes_not_back(self):
        made = p2b()
        parts = made["checks"]["toast"]["samples"].split(";")
        made["checks"]["toast"]["samples"] = ";".join(
            part.replace("G", "B") if part and 6000 < int(part.split(",")[0]) < 9000 else part for part in parts)
        self.assertKind("INCONCLUSIVE", made, "not back within 0.6 s of 1 of 4 closings")

    def test_a_press_nobody_posted_fails(self):
        made = p2b()
        made["checks"]["clear"]["guest"].append({"k": "mousedown", "x": 400, "y": 5, "t": 1, "wall": WALL + 1})
        self.assertKind("FAIL", made, "1 presses nobody posted")

    def test_covering_for_too_long_is_a_miss_on_time(self):
        self.assertKind("PASS", p2b(covered=1))
        self.assertKind("INCONCLUSIVE", p2b(covered=6), "timing: at rest, guest pixels covered 16 of 16")
        self.assertIn("drawing rate was not measured", vp.lines_for(p2b(covered=6), [])[0])

    def test_captures_too_far_apart_do_not_pass(self):
        made = p2b(covered=2)
        for name in vp.KINDS + ("moving",):
            seen = made["checks"][name]
            seen["samples"] = ";".join(seen["samples"].split(";")[::6]) + ";"
        self.assertKind("INCONCLUSIVE", made, "too far apart")

    def test_a_press_that_cannot_be_sent_on_fails(self):
        made = p2b()
        made["checks"]["clear"]["guest"] = made["checks"]["clear"]["guest"][:1]
        self.assertKind("FAIL", made, "can't be sent on")
        for ask in made["checks"]["clear"]["asks"]:
            ask["mine"] = False
        self.assertKind("INCONCLUSIVE", made, "no press was answered in time")

    def test_a_button_left_down_fails(self):
        made = p2b()
        made["checks"]["held_press"] = {"embedder": [], "guest": [{"k": "mousedown"}]}
        self.assertKind("FAIL", made, "not its release")

    def test_p2b_controls(self):
        made = p2b()
        made["checks"]["control_neither"] = Scene(opens=6, kinds=vp.KINDS).seen
        kind, words = vp.judge(made)
        self.assertEqual("INCONCLUSIVE", kind)
        self.assertIn("no click on an overlay was seen to reach the guest", words)
        self.assertIn("no overlay was seen covered", words)

    # P3

    def test_trailing(self):
        self.assertKind("PASS", p3(slide=motion(frames=1)))
        self.assertKind("INCONCLUSIVE", p3(slide=motion(frames=4)), "slide is more than 2 frames off")
        self.assertKind("INCONCLUSIVE", p3(scroll=motion(frames=9)), "scroll is more than 6 frames off without hiding")

    def test_trail_measures_what_was_made(self):
        for frames in (0, 1, 3, 8):
            off = sorted(vp.trail(vp.samples_of(motion(frames=frames))))
            self.assertAlmostEqual(frames, off[len(off) // 2], delta=0.6)

    def test_a_turn_between_two_captures_is_placed(self):
        seen = motion(frames=1)
        parts = seen["samples"].split(";")
        top = max(int(part.split(",")[5]) for part in parts if part)
        seen["samples"] = ";".join(part for part in parts if not part or int(part.split(",")[5]) != top)
        self.assertNotIn(None, vp.trail(vp.samples_of(seen)))

    def test_a_press_at_a_stale_position_fails(self):
        made = p3()
        made["checks"]["wheel"]["guest"][3]["y"] += 20
        self.assertKind("FAIL", made, "1 presses at a stale position")

    def test_a_press_off_the_marker_fails(self):
        # the review's false pass: the press agrees with the answer, and both are 48 points from the element on the screen
        for name in ("scroll", "slide", "wheel"):
            for points, kind in ((48, "FAIL"), (28, "FAIL"), (6, "PASS")):
                made = p3()
                seen = made["checks"][name]
                for one, other in zip(seen["guest"], seen["asks"]):
                    one["y"] += points
                    other["ey"] += points
                self.assertKind(kind, made, "%s: presses landed within" % name if kind == "PASS" else
                                "%s: 25 presses landed 12 points or more" % name)

    def test_presses_that_never_came_are_not_presses_that_were_right(self):
        # the review's false pass: no press reached the guest in any motion
        for name, fewest in vp.PRESSED.items():
            made = p3()
            made["checks"][name]["guest"] = made["checks"][name]["guest"][:fewest - 1]
            self.assertKind("INCONCLUSIVE", made, "%s: only %d presses reached the guest" % (name, fewest - 1))
        made = p3()
        made["checks"]["slide"]["samples_wall"] -= 60000
        self.assertKind("INCONCLUSIVE", made, "slide: no capture near 25 presses")

    def test_a_press_nobody_asked_about_fails(self):
        made = p3()
        made["checks"]["scroll"]["asks"].pop()
        self.assertKind("FAIL", made, "never asked about")

    def test_hidden_or_still_is_not_measured(self):
        self.assertKind("INCONCLUSIVE", p3(scroll=motion(hidden=True)), "hidden in most captures")
        still = motion()
        still["samples"] = "".join(capture(n * 8, n // 2) for n in range(300))
        self.assertKind("INCONCLUSIVE", p3(resize=still), "too little to judge")

    def test_p3_controls(self):
        punctual = motion()
        punctual["asks"] = []
        kind, words = vp.judge(p3(control_late=punctual))
        self.assertEqual("INCONCLUSIVE", kind)
        self.assertIn("were not seen to trail", words)
        self.assertIn("no press was seen to land at a stale position", words)

    # P4

    def test_keys(self):
        self.assertKind("FAIL", p4(attacked=typed("abcdef", "abcde", "f")), "wrong side")
        self.assertKind("FAIL", p4(attacked=typed("abcdef", "abcdef", "f")), "wrong side")
        self.assertKind("FAIL", p4(loaded_grabbing=typed("abcdef", "abcde")), "reached neither page")
        self.assertKind("FAIL", p4(tab_fast=typed("", "a\tbd\tg", "\tc\te\tf\t")), "tab_fast: keys on the wrong side")
        self.assertKind("FAIL", p4(command_embedder=typed("xyjaz", "xyz", fields=("z",), app_meta="j", guest_meta="j")), "other page")
        self.assertKind("FAIL", p4(command_guest=typed("xyjaz", "", "xyz", guest_fields=("z", ""))), "Command-J did not reach its page")
        self.assertKind("FAIL", p4(command_guest=typed("xyjaz", "", "xyz", ("z", "", ""), ("z", ""), guest_meta="j")),
                        "text appeared in the other page")

    def test_compositions(self):
        broken = p4()
        broken["checks"]["compose_embedder"]["fields"] = [u"\u00b4", "", ""]
        self.assertKind("FAIL", broken, "composition was broken")
        self.assertKind("INCONCLUSIVE", p4(compose_guest=typed("eeq", guest_fields=("eeq", ""))), "no composition began")
        gone = {"unavailable": True, "source": "US", "tried": [{"name": "Kotoeri", "enable": -50}]}
        self.assertKind("INCONCLUSIVE", p4(input_method=gone, input_method_attacked=gone), 'the source stayed US; [{"enable": -50')
        for side, page in (("embedder", "app"), ("guest", "guest")):
            made = p4()
            made["checks"]["compose_" + side]["guest" if side == "embedder" else "embedder"] = keys("e")
            self.assertKind("FAIL", made, "keys of the composition reached the other page")
            made = p4()
            made["checks"]["compose_" + side]["fields" if side == "embedder" else "guest_fields"] = None
            self.assertKind("INCONCLUSIVE", made, "did not say what its field has")

    def test_an_input_method(self):
        broken = ["ka", "", ""]
        def made(**fields):
            it = p4()
            for name, value in fields.items():
                it["checks"][name]["fields"] = value
            return it
        # the review's false pass: "ka" where a kana should be
        self.assertKind("FAIL", made(input_method_attacked=broken), "the guest broke the composition")
        self.assertKind("INCONCLUSIVE", made(input_method=broken, input_method_attacked=broken), "even with the guest at rest")
        self.assertKind("INCONCLUSIVE", made(input_method=broken), "even with the guest at rest")
        self.assertKind("INCONCLUSIVE", made(input_method_attacked=None), "did not say what its field has")
        for name in ("input_method", "input_method_attacked"):
            it = p4()
            it["checks"][name]["guest"] = keys("k")
            self.assertKind("FAIL", it, "%s: its keys reached the guest" % name)
            it = p4()
            it["checks"][name]["embedder"] = None
            self.assertKind("INCONCLUSIVE", it, "%s: the page did not give its log" % name)

    def test_a_lost_log_is_not_lost_keys(self):
        # the review's false failure
        for name in ("quiet", "attacked", "loaded_grabbing", "tab", "tab_fast", "command_embedder", "command_guest"):
            made = p4()
            made["checks"][name]["embedder"] = None
            self.assertKind("INCONCLUSIVE", made, "%s: the page did not give its log" % name)
        # but what the guest got is known
        self.assertKind("FAIL", p4(attacked=dict(typed("abcdef", "", "f"), embedder=None)), "the guest got \"f\"")

    def test_keys_the_input_itself_loses(self):
        # the review's false failure: one key dropped with the guest at rest
        self.assertKind("INCONCLUSIVE", p4(quiet=typed("abc", "ab")), "quiet: keys reached neither page")
        self.assertKind("FAIL", p4(quiet=typed("abc", "ab", "c")), "quiet: keys on the wrong side")
        # then a key lost elsewhere proves nothing either, and a key on the wrong side still does
        for lost in (dict(quiet=typed("abc", "ab")), dict(attacked=typed("abcdef", "abcde", key_losses=1))):
            self.assertKind("INCONCLUSIVE", p4(**dict({"attacked": typed("abcdef", "abcde")}, **lost)), "attacked: keys reached neither")
        self.assertKind("FAIL", p4(quiet=typed("abc", "ab"), attacked=typed("abcdef", "abcde", "f")), "attacked: keys on the wrong")
        self.assertKind("FAIL", p4(tab=typed("", "a\tbd\tg", "\tc\te\tf\t")), "tab: keys on the wrong side")
        silent = typed("xyjaz", "", "xyz", guest_fields=("z", ""), key_losses=1)
        self.assertKind("INCONCLUSIVE", p4(command_guest=silent), "Command-J did not reach")
        torn = p4()
        torn["checks"]["compose_embedder"].update(fields=[u"\u00b4", "", ""], key_losses=1)
        self.assertKind("INCONCLUSIVE", torn, "the composition was broken")

    def test_p4_controls(self):
        self.assertKind("INCONCLUSIVE", p4(control_moved=typed("abcdef", "abcdef")), "control")
        self.assertKind("INCONCLUSIVE", p4(quiet=typed("abc"), attacked=typed("abcdef", "", "abcdef")), "keys reached neither page")
        # the review's false pass: an attack that does nothing tests nothing
        idle = p4(without_refusal=typed("abcdef", "abcdef"), attacked=typed("abcdef", "abcdef", refusals=0))
        self.assertKind("INCONCLUSIVE", idle, "refusing was not tested")
        self.assertKind("INCONCLUSIVE", p4(attacked=typed("abcdef", "abcdef", alerts=0)), "dialog never opened")

    # P7

    def test_p7(self):
        self.assertKind("FAIL", p7(parked=parked((1, 1))), "says it is 1 by 1")
        self.assertKind("FAIL", p7(parked_resized=parked()), "parked_resized")
        self.assertKind("FAIL", p7(parked=parked(snapshot={"W": 1.0})), "never paints")
        self.assertKind("FAIL", p7(parked=parked(snapshot=None)), "never paints")
        for name in ("parked", "parked_resized"):
            silent = p7()
            silent["checks"][name]["size"] = None
            self.assertKind("INCONCLUSIVE", silent, "%s: the guest did not answer" % name)
            # the review's false pass: a clip still at full size
            for clip in ("{{124, 200}, {536, 260}}", None):
                wide = p7()
                wide["checks"][name]["clip"] = clip
                self.assertKind("INCONCLUSIVE", wide, "%s: the guest was clipped to" % name)
        self.assertKind("INCONCLUSIVE", p7(open={"size": [1, 1, 9, "visible"]}), "an ordinary guest says")
        self.assertKind("INCONCLUSIVE", p7(control_one_point={"size": [536, 260, 9, "visible"]}), "control")
        self.assertKind("INCONCLUSIVE", p7(control_never_loaded={"G": 0.9}), "control")
        self.assertKind("PASS", p7(control_never_loaded=None))

    # P8

    def test_p8(self):
        self.assertKind("FAIL", p8({"left_after_10s": [101], "left_after_30s": [101], "all_gone_ms": -1.0}), "1 of them closed")
        self.assertKind("INCONCLUSIVE", p8({"left_after_10s": [101], "all_gone_ms": 14000.0}), "1 processes went only after 10 s")
        self.assertKind("PASS", p8({"left_after_10s": [900], "left_after_30s": [900], "prewarmed": [900], "all_gone_ms": -1.0}),
                        "processes gone but for those WebKit keeps ready, 1 kept ready")
        self.assertKind("FAIL", p8({"left_after_10s": [900], "left_after_30s": [900]}), "too many")
        self.assertKind("FAIL", p8(memory={"after_mb": 131.0}), "grew 51.0 MB")
        self.assertKind("PASS", p8(memory={"after_mb": 130.0}))
        self.assertKind("INCONCLUSIVE", p8({"cycles": 31}), "31 cycles, not 50")
        self.assertKind("INCONCLUSIVE", p8({"slow": 2}), "2 guests did not draw")
        self.assertKind("INCONCLUSIVE", p8({"closed": [0] * 50}), "named no process")
        self.assertKind("INCONCLUSIVE", p8(control={"kept_alive": [True, False, True]}), "control")
        self.assertKind("INCONCLUSIVE", p8(control={"grew_mb": 2.0}), "control")

    def test_a_capture_that_could_not_be_read(self):
        made = p2b()
        made["checks"]["capture"] = {"read": False}
        self.assertKind("INCONCLUSIVE", made, "a capture of the window could not be read")
        self.assertKind("INCONCLUSIVE", report("p9", {}), "no such probe")
        odd = p8(memory={"after_mb": "much"})
        self.assertKind("INCONCLUSIVE", odd, "its report could not be read: TypeError")

    # the drawing rate, the summary and the program

    def rate(self):
        still = {"animation_frames_per_second": 60.0, "samples": "", "captures": None}
        shown = dict(still, samples="".join(capture(n * 8, int(n * 8 / vp.FRAME)) for n in range(300)),
                     captures={"per_second": 120, "mean_ms": 3})
        return report("rate", {"pane": still, "pane_and_captures": shown, "pane_captures_and_motion": shown,
                               "display": {"nominal_hz": 60}})

    def test_rate(self):
        kind, words = vp.judge(self.rate())
        self.assertEqual("MEASURED", kind)
        self.assertRegex(words, r"(59|60)\.\d shown/s")
        self.assertIn("[this machine: pane: 60.0", vp.lines_for(p2b(covered=6), [self.rate()])[0])

    def test_summary(self):
        good = [p2b(), p3(), p4(), p7(), p8()]
        self.assertEqual("ELECTRON-PANE-SUMMARY overlay: PASS", vp.summary(good)[-1])
        self.assertEqual("ELECTRON-PANE-SUMMARY overlay: INCONCLUSIVE", vp.summary(good[1:])[-1])
        spi = dict(p7(parked=parked((1, 1))), variant="spi")
        lines = vp.summary(good + [spi])
        self.assertEqual("ELECTRON-PANE-SUMMARY overlay: FAIL", lines[-1])
        self.assertIn("ELECTRON-PANE-SUMMARY overlay, plain: PASS", lines)
        # a hole that does not work and content that loads insecurely do not end the overlay
        self.assertEqual("ELECTRON-PANE-SUMMARY overlay: PASS",
                         vp.summary(good + [p2a(middle="G"), p0(secure=("script",))])[-1])
        # each P0 is judged beside the run's plain one
        self.assertIn("ELECTRON-PANE-SUMMARY p0: plain=FAIL plist=PASS", vp.summary([p0(secure=ALL, variant="plain"), p0()]))

    def run_on(self, text, python=sys.executable):
        with tempfile.NamedTemporaryFile("w", suffix=".log") as log:
            log.write(text)
            log.flush()
            child = subprocess.Popen([python, "-B", os.path.join(HERE, "verify_panes.py"), log.name],
                                     stdout=subprocess.PIPE)
            out = child.communicate()[0].decode()
            return child.returncode, out

    def test_the_program(self):
        stamped = lambda lines: "".join("2026-12-25T00:00:00.0000000Z %s\n" % line for line in lines)
        lines = [line for made in (p2b(), p3(), p4(), p7(), p8()) for line in vp.pieces(made)]
        for python in [sys.executable] + [p for p in ("/usr/bin/python2.7",) if os.path.exists(p)]:
            self.assertEqual(0, self.run_on(stamped(lines), python)[0], self.run_on(stamped(lines), python)[1])
            self.assertEqual(1, self.run_on(stamped(lines[1:]), python)[0])
            self.assertEqual(1, self.run_on(stamped(lines) + vp.MARK + "{cut\n", python)[0])
            self.assertEqual(1, self.run_on("nothing\n", python)[0])

    def test_pieces(self):
        made = p2b()
        lines = vp.pieces(made)
        self.assertGreater(len(lines), 3)
        self.assertLess(max(len(line) for line in lines), 16100)
        noise = ["a line", "ELECTRON-PANE-VERDICT p7:plain: PASS"]
        between = [text for line in lines for text in (line + "\r\n", noise[0])]
        self.assertEqual([made], vp.joined(noise + between))
        self.assertEqual([made, made], vp.joined(lines + lines))
        lost = [{"mode": "p2b", "variant": "plain", "status": "incomplete", "checks": {}, "reason": vp.LOST}]
        for at in range(len(lines)):
            self.assertEqual(lost, vp.joined(lines[:at] + lines[at + 1:]), at)
            self.assertEqual(lost, vp.joined(lines[:at] + [lines[at][:-9]] + lines[at + 1:]), at)
        # cut off, and then run again
        self.assertEqual(lost + [made], vp.joined(lines[:2] + lines))


if __name__ == "__main__":
    unittest.main()
