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
                     "samples_wall": WALL, "stall_hides": 0, "captures": {}, "guest_mouse_moves": 3}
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


def p2b(**scene):
    clear = Scene(opens=1).seen
    clear.update(embedder=[], samples="".join(capture(n * 8, n // 2) for n in range(200)))
    clear["posted"], clear["asks"], clear["guest"] = [], [], [{"k": "wheel", "x": 20, "y": 100, "t": 9, "wall": WALL}]
    maker = Scene(opens=0)
    maker.seen = clear
    for n in range(5):
        maker.click(140 + n, 300, 200 * n, False, True, False)
    checks = {"clear": clear, "held_press": {"guest": [{"k": "mousedown"}, {"k": "mouseup"}]}}
    for kind in vp.KINDS:
        checks[kind] = Scene(opens=4, kinds=(kind,), **scene).seen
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
        "input_method": typed("ka", fields=(u"\u304b", "", ""), source="Kotoeri"),
        "control_moved": typed("abcdef", "abc", "def"), "without_refusal": typed("abcdef", "ab", "cdef"),
    }
    checks["compose_embedder"]["embedder"] = checks["input_method"]["embedder"] = checks["compose_guest"]["guest"] = begun
    checks.update(change)
    return report("p4", checks)


def p7(**change):
    checks = {"open": {"size": [536, 260, 9, "visible"]}, "parked": {"size": [536, 260, 9, "visible"], "snapshot": {"G": 0.94}},
              "parked_animates": {"two_frames": True}, "parked_resized": {"size": [436, 200, 9, "visible"]},
              "control_one_point": {"size": [1, 1, 9, "visible"]}, "control_never_loaded": {"W": 1.0}}
    checks.update(change)
    return report("p7", checks)


def p8(cycles=None, memory=None, control=None):
    return report("p8", {
        "cycles": dict({"cycles": 50, "slow": 0, "seconds": 40.0, "closed": list(range(100, 150)), "left_after_10s": [],
                        "left_after_30s": [], "all_gone_ms": 800.0, "prewarmed": [], "cached": 0}, **(cycles or {})),
        "memory": dict({"before_mb": 80.0, "after_five_mb": 90.0, "after_mb": 100.0}, **(memory or {})),
        "control": dict({"kept_alive": [True] * 3, "grew_mb": 60.0}, **(control or {}))})


def p0(secure=(), control=("script", "frame", "fetch"), legs=("served", "simulated"), hits=()):
    ran = lambda parts: dict((part, part in parts) for part in ("script", "frame", "fetch", "xhr", "image"))
    checks = {"control": {"loaded": True, "address": "http: false", "ran": ran(control)}}
    for leg in legs:
        checks[leg] = {"loaded": True, "address": "https: true", "ran": ran(secure)}
    return report("p0", checks, hits=[{"origin": "http", "path": path} for path in hits])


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
    def assertKind(self, kind, made, words=""):
        got = vp.judge(made)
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
            self.assertNotEqual("PASS", vp.judge(garbled)[0])

    def test_input_past_the_window_server_never_passes(self):
        for make in (p2a, p2b, p3, p4):
            made = make()
            made["checks"]["input"] = {"channel": "application"}
            self.assertKind("INCONCLUSIVE", made, "window server took no posted input")

    def test_an_unfinished_probe_keeps_its_failure(self):
        made = p4(attacked=typed("abcdef", "abc", "def"))
        self.assertKind("FAIL", dict(made, status="incomplete", reason="timeout"), "wrong side")

    # P0

    def test_p0(self):
        for part in ("script", "frame", "fetch", "xhr"):
            self.assertKind("FAIL", p0(secure=(part,)), "loaded %s over http" % part)
        self.assertKind("FAIL", p0(hits=["/p0/script.js?leg=served"]), "served")
        self.assertKind("PASS", p0(hits=["/p0/script.js?leg=control"]))
        self.assertKind("PASS", p0(secure=("image",)), "which no limit covers")
        self.assertKind("INCONCLUSIVE", p0(control=("script", "frame")), "fetch did not load")
        self.assertKind("INCONCLUSIVE", p0(legs=()), "no https page loaded")
        self.assertKind("PASS", p0(legs=("simulated",)), "https pages: simulated")
        plain = p0()
        for leg in ("served", "simulated"):
            plain["checks"][leg]["address"] = "http: false"
        self.assertKind("INCONCLUSIVE", plain, "no https page loaded")

    # P2a

    def test_p2a(self):
        self.assertKind("FAIL", p2a(middle="G"), "pixels in the hole")
        self.assertKind("FAIL", p2a(middle="C"), "pixels in the hole")
        self.assertKind("FAIL", p2a(inside="guest"), "a click in the hole reached the guest")
        self.assertKind("INCONCLUSIVE", p2a(inside="nobody"), "neither page")
        self.assertKind("INCONCLUSIVE", p2a(control="W"), "control")

    # P2b

    def test_a_click_on_an_overlay_fails(self):
        self.assertKind("FAIL", p2b(wrong=True), "on an overlay")

    def test_one_click_on_an_overlay_is_enough(self):
        made = p2b()
        seen = made["checks"]["moving"]
        on = next(ask for ask in seen["asks"] if not ask["mine"])
        on["mine"] = True
        seen["guest"].append({"k": "mousedown", "x": on["ex"], "y": on["ey"], "t": on["t"], "wall": on["wall"] + 4})
        self.assertKind("FAIL", made, "got 1 clicks on an overlay")

    def test_a_press_answered_before_the_overlay_opened_is_the_guests(self):
        made = p2b()
        seen = made["checks"]["moving"]
        ask = next(ask for ask in seen["asks"] if ask["mine"])
        opened = next(e for e in seen["embedder"] if e["k"] == "open" and e["t"] > ask["t"])
        opened["t"] = ask["t"] + 0.1
        opened["wall"] = ask["wall"] + 0.1
        self.assertKind("PASS", made)

    def test_a_click_both_pages_got_fails(self):
        made = p2b()
        seen = made["checks"]["clear"]
        seen["embedder"].append({"k": "mousedown", "x": 140, "y": 300, "t": 5, "wall": WALL + 5, "at": "content"})
        self.assertKind("FAIL", made, "reached both pages")

    def test_a_wheel_on_an_overlay_fails(self):
        made = p2b()
        seen = made["checks"]["menu"]
        seen["asks"].append({"kind": "wheel", "x": 150, "y": 300, "ms": 3, "wall": WALL + 350, "mine": True, "late": False, "t": 353})
        seen["guest"].append({"k": "wheel", "x": 26, "y": 100, "t": 1, "wall": WALL + 355})
        self.assertKind("FAIL", made, "wheel events on an overlay")

    def test_a_guest_that_never_hides_or_never_returns_fails(self):
        self.assertKind("FAIL", p2b(covered=99), "never hidden")
        made = p2b()
        made["checks"]["clear"]["samples"] = made["checks"]["clear"]["samples"].replace("G", "B")
        self.assertKind("FAIL", made, "stays hidden with nothing over it")
        made = p2b()
        made["checks"]["toast"]["samples"] = made["checks"]["toast"]["samples"].replace("G", "B")
        self.assertKind("FAIL", made, "stays hidden after it closes")

    def test_covering_for_too_long_is_a_miss_on_time(self):
        self.assertKind("PASS", p2b(covered=1))
        self.assertKind("INCONCLUSIVE", p2b(covered=6), "timing: guest pixels covered")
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
        made["checks"]["held_press"] = {"guest": [{"k": "mousedown"}]}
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
        self.assertKind("FAIL", p4(command_guest=typed("xyjaz", "", "xyz", guest_fields=("z", ""))), "Command-J reached neither")
        self.assertKind("FAIL", p4(command_guest=typed("xyjaz", "", "xyz", ("z", "", ""), ("z", ""), guest_meta="j")),
                        "text appeared in the other page")

    def test_compositions(self):
        broken = p4()
        broken["checks"]["compose_embedder"]["fields"] = [u"\u00b4", "", ""]
        self.assertKind("FAIL", broken, "composition was broken")
        self.assertKind("INCONCLUSIVE", p4(compose_guest=typed("eeq", guest_fields=("eeq", ""))), "no composition began")
        self.assertKind("INCONCLUSIVE", p4(input_method={"unavailable": True, "source": "US"}), "no input method")

    def test_p4_controls(self):
        self.assertKind("INCONCLUSIVE", p4(control_moved=typed("abcdef", "abcdef")), "control")
        self.assertKind("INCONCLUSIVE", p4(quiet=typed("abc")), "no posted key reached either page")
        self.assertKind("INCONCLUSIVE", p4(attacked=typed("abcdef", "abcdef", alerts=0)), "dialog never opened")

    # P7

    def test_p7(self):
        self.assertKind("FAIL", p7(parked={"size": [1, 1, 9, "visible"], "snapshot": {"G": 0.9}}), "says it is 1 by 1")
        self.assertKind("FAIL", p7(parked_resized={"size": [536, 260, 9, "visible"]}), "parked_resized")
        self.assertKind("FAIL", p7(parked={"size": [536, 260, 9, "visible"], "snapshot": {"W": 1.0}}), "never paints")
        self.assertKind("FAIL", p7(parked={"size": [536, 260, 9, "visible"], "snapshot": None}), "never paints")
        self.assertKind("INCONCLUSIVE", p7(parked={"size": None, "snapshot": {"G": 0.9}}), "did not answer")
        self.assertKind("INCONCLUSIVE", p7(control_one_point={"size": [536, 260, 9, "visible"]}), "control")
        self.assertKind("INCONCLUSIVE", p7(control_never_loaded={"G": 0.9}), "control")

    # P8

    def test_p8(self):
        self.assertKind("FAIL", p8({"left_after_10s": [101], "left_after_30s": [101], "all_gone_ms": -1.0}), "1 of them closed")
        self.assertKind("INCONCLUSIVE", p8({"left_after_10s": [101], "all_gone_ms": 14000.0}), "after 14.0 s, not 10")
        self.assertKind("PASS", p8({"left_after_10s": [900], "left_after_30s": [900], "prewarmed": [900]}), "1 kept ready")
        self.assertKind("FAIL", p8({"left_after_10s": [900], "left_after_30s": [900]}), "too many")
        self.assertKind("FAIL", p8(memory={"after_mb": 131.0}), "grew 51.0 MB")
        self.assertKind("PASS", p8(memory={"after_mb": 130.0}))
        self.assertKind("INCONCLUSIVE", p8({"cycles": 31}), "31 cycles, not 50")
        self.assertKind("INCONCLUSIVE", p8({"closed": [0] * 50}), "named no process")
        self.assertKind("INCONCLUSIVE", p8(control={"kept_alive": [True, False, True]}), "control")
        self.assertKind("INCONCLUSIVE", p8(control={"grew_mb": 2.0}), "control")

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
        spi = dict(p7(parked={"size": [1, 1], "snapshot": {"G": 1}}), variant="spi")
        lines = vp.summary(good + [spi])
        self.assertEqual("ELECTRON-PANE-SUMMARY overlay: FAIL", lines[-1])
        self.assertIn("ELECTRON-PANE-SUMMARY overlay, plain: PASS", lines)
        # a hole that does not work and content that loads insecurely do not end the overlay
        self.assertEqual("ELECTRON-PANE-SUMMARY overlay: PASS",
                         vp.summary(good + [p2a(middle="G"), p0(secure=("script",))])[-1])

    def run_on(self, text, python=sys.executable):
        with tempfile.NamedTemporaryFile("w", suffix=".log") as log:
            log.write(text)
            log.flush()
            child = subprocess.Popen([python, "-B", os.path.join(HERE, "verify_panes.py"), log.name],
                                     stdout=subprocess.PIPE)
            out = child.communicate()[0].decode()
            return child.returncode, out

    def test_the_program(self):
        log = "".join("2026-12-25T00:00:00.0000000Z %s%s\n" % (vp.MARK, json.dumps(made))
                      for made in (p2b(), p3(), p4(), p7(), p8()))
        for python in [sys.executable] + [p for p in ("/usr/bin/python2.7",) if os.path.exists(p)]:
            self.assertEqual(0, self.run_on(log, python)[0], self.run_on(log, python)[1])
            self.assertEqual(1, self.run_on(log + vp.MARK + "{cut\n", python)[0])
            self.assertEqual(1, self.run_on("nothing\n", python)[0])


if __name__ == "__main__":
    unittest.main()
