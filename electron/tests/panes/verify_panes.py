#!/usr/bin/env python3
# platform: host-agnostic -- python3 off the guest; Python 2.7 in it, where run_panes.py imports this
# spec: electron-webview-design-draft.md (revision 4) section 3 -- the limits, which are the design's; a run that misses only a
#       limit on time (P2b's and P3's frames, P8's seconds) is INCONCLUSIVE, and input on the wrong side is FAIL anywhere
"""usage: verify_panes.py LOG

LOG is a job log with run_panes.py's lines. Joins the ELECTRON-PANE pieces of each report, judges it again and prints the verdicts and the summary; exit
0 only when the overlay passes. A probe that did not finish, whose control did not see what it should, or which could not
measure closely enough is INCONCLUSIVE, never PASS; a failure that an unfinished probe did see still counts.
"""
from __future__ import print_function

import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, os.pardir))                                   # as built: probes/panes
sys.path.insert(0, os.path.join(HERE, os.pardir, "probes"))                         # in the checkout
import verify  # noqa: E402  (electron/tests/probes/verify.py: the pinned WebKit)

MARK = "ELECTRON-PANE "
ascii_only = verify.ascii_only
PIECE = 16000             # characters of a report in one line: a log is known to keep lines of 27 KB, not of 200 KB
FRAME = 1000.0 / 60       # the design's frame: 60 Hz
COVER_FRAMES = 3          # P2b: guest pixels over an overlay
# P2b: how long after an overlay opened a click may arrive and be INCONCLUSIVE rather than FAIL. The page is asked and then
# the click is sent on, so an overlay can always open in between; one frame is as soon as anyone could see that it had.
ARRIVAL_MS = 17
# P3: how far from its element, in points, a press may land; three frames of the motions here, whose element moves 4 a frame
STALE_POINTS = 12
TRAIL_FRAMES, TRAIL_SHARE = 2, 0.05   # P3: more than 2 frames behind in over 5% of samples
TRAIL_MOST = 6            # P3: without hiding
SETTLE_MS = 250           # P3: captures at the start of a motion that are not judged
GONE_MS = 10000           # P8
GROWTH_MB = 50            # P8
PANE_LEFT = 124           # pages/embedder.html: the element's left edge
OVERLAY = ("p2b", "p3", "p4", "p7", "p8")  # any of these failing ends the overlay
KINDS = ("menu", "modal", "toast", "tooltip", "transparent")


class Findings(object):
    """What was found, worst first: a failure outranks what could not be told, which outranks a pass."""

    def __init__(self):
        self.failures, self.doubts, self.numbers = [], [], []

    def fail(self, text):
        self.failures.append(text)

    def doubt(self, text):
        self.doubts.append(text)

    def number(self, text):
        self.numbers.append(text)

    def verdict(self):
        kind = "FAIL" if self.failures else "INCONCLUSIVE" if self.doubts else "PASS"
        said = [text for text in self.failures + self.doubts]
        return kind, "; ".join(said + self.numbers)


# ---- a report in the log

LOST = "the log lost part of its report"


def pieces(report):
    """REPORT as lines for the log. Each names its run, its number and how many there are, and ends in "|", so that a line
    the log cut or lost is known."""
    text = json.dumps(report, sort_keys=True, separators=(",", ":"))
    parts = [text[at:at + PIECE] for at in range(0, len(text), PIECE)]
    return ["%s%s:%s %d/%d %s|" % (MARK, report["mode"], report["variant"], n + 1, len(parts), part)
            for n, part in enumerate(parts)]


def joined(lines):
    """The reports in a log's LINES. One with a piece cut or lost is kept as one that did not finish."""
    found, open_ = [], {}

    def close(name):
        parts, count = open_.pop(name)
        try:
            if sorted(parts) != list(range(1, count + 1)):
                raise ValueError
            report = json.loads("".join(parts[n] for n in range(1, count + 1)))
            if not isinstance(report, dict):
                raise ValueError
        except ValueError:
            mode, _, variant = name.partition(":")
            report = {"mode": mode, "variant": variant, "status": "incomplete", "checks": {},
                      "reason": LOST}
        found.append(report)

    for line in lines:
        if MARK not in line:
            continue
        words = line.split(MARK, 1)[1].split(" ", 2)
        try:
            name, (at, count) = words[0], [int(number) for number in words[1].split("/")]
        except (IndexError, ValueError):
            name, at, count = words[0].strip() or "?", 1, 1
        text = words[2].rstrip("\r\n") if len(words) > 2 else ""
        if name in open_ and (at in open_[name][0] or count != open_[name][1]):
            close(name)
        parts = open_.setdefault(name, ({}, count))[0]
        if text.endswith("|"):  # one the log cut is one it lost
            parts[at] = text[:-1]
        if at == count:
            close(name)
    for name in sorted(open_):
        close(name)
    return found


# ---- reading what a probe wrote

def entries(value):
    return [entry for entry in value if isinstance(entry, dict)] if isinstance(value, list) else []


def of_kind(log, kind):
    return [entry for entry in entries(log) if entry.get("k") == kind]


def samples_of(seen):
    """The captures: dictionaries with times in ms, and the page's frame number counted on past its wrap at 64."""
    found, frame, last = [], None, None
    for text in (seen.get("samples") or "").split(";"):
        parts = text.split(",")
        if len(parts) != 9:
            continue
        try:
            numbers = [int(part) for part in parts[:8]]
        except ValueError:
            continue
        t, took, shown, opened, marker_top, marker_bottom, pane_top, pane_bottom = numbers
        if shown >= 0:
            frame = shown if frame is None else frame + (shown - last) % 64
            last = shown
        found.append({"t": t / 10.0, "end": (t + took) / 10.0, "frame": frame, "readable": shown >= 0, "open": opened,
                      "marker": (marker_top, marker_bottom), "pane": (pane_top, pane_bottom), "middle": parts[8]})
    return found


def shown_rate(samples):
    """Frames a second that reached the window server, as the captures saw them; at most the captures' own rate."""
    readable = [s for s in samples if s["readable"]]
    if len(readable) < 2 or readable[-1]["t"] <= readable[0]["t"]:
        return 0.0
    changes = sum(1 for a, b in zip(readable, readable[1:]) if a["frame"] != b["frame"])
    return changes * 1000.0 / (readable[-1]["t"] - readable[0]["t"])


def openings(log):
    """Each overlay's stretch: its kind, its box, and when it opened and closed, on the page's clock and on the wall's."""
    found, current = [], None
    for entry in entries(log):
        if entry.get("k") == "open":
            current = {"kind": entry.get("kind"), "rect": entry.get("rect"), "from": entry["t"], "wall": entry["wall"],
                       "to": float("inf"), "wall_to": float("inf")}
            found.append(current)
        elif entry.get("k") == "close" and current:
            current["to"], current["wall_to"], current = entry["t"], entry["wall"], None
    return found


def over(opening, x, y):
    left, top, right, bottom = opening["rect"]
    return left <= x < right and top <= y < bottom


def presses(seen):
    """What became of each posted click: who got it, and the overlay it was on, if any."""
    guest = of_kind(seen.get("guest"), "mousedown")
    page = of_kind(seen.get("embedder"), "mousedown")
    dropped = [entry for entry in entries(seen.get("swallowed")) if entry.get("type") == "mousedown"]
    asks = [ask for ask in entries(seen.get("asks")) if ask.get("kind") == "press"]
    opened = openings(seen.get("embedder"))
    found = []
    used = set()

    def take(log, x, y, after):
        """The first entry not yet matched at X (and Y), no more than 3 s after the click; clicks at one x are 8 s apart."""
        for entry in log:
            if id(entry) not in used and abs(entry["x"] - x) < 0.6 and (y is None or abs(entry["y"] - y) < 0.6) \
                    and ("wall" not in entry or after - 20 <= entry["wall"] <= after + 3000):
                used.add(id(entry))
                return entry
        return None

    for click in entries(seen.get("posted")):
        if click.get("kind") not in ("click", "in", "out"):
            continue
        x, y, wall = click["x"], click["y"], click["wall"]
        got = {"posted": click, "guest": take(guest, x - PANE_LEFT, None, wall), "page": take(page, x, y, wall),
               "swallowed": take(dropped, x, y, wall), "ask": take(asks, x, y, wall), "overlay": None}
        got["late"] = 0
        for opening in opened:
            if not over(opening, x, y):
                continue
            if got["guest"]:
                # when it arrived, whatever was answered before
                on = opening["wall"] <= got["guest"]["wall"] < opening["wall_to"]
                if on:
                    got["late"] = got["guest"]["wall"] - opening["wall"]
            elif got["ask"] and got["ask"].get("t", -1) >= 0:
                on = opening["from"] <= got["ask"]["t"] < opening["to"]
            else:
                on = opening["wall"] <= wall < opening["wall_to"]
            if on:
                got["overlay"] = opening["kind"]
        found.append(got)
    return found, [entry for entry in guest if id(entry) not in used]


def wheels_over(seen):
    """Wheel events the guest got at a point that was an overlay's when they arrived, as ms after the opening: those that
    began a burst, which the page was asked about, and those that followed, which it was not."""
    asks = [ask for ask in entries(seen.get("asks")) if ask.get("kind") == "wheel" and ask.get("mine") and not ask.get("late")]
    opened, first, later, begun = openings(seen.get("embedder")), [], [], set()
    for wheel in of_kind(seen.get("guest"), "wheel"):
        # the question its burst began with: the last one asked before it arrived
        before = [ask for ask in asks if ask["wall"] <= wheel["wall"] + 5]
        if not before:
            continue
        ask = before[-1]
        begins = id(ask) not in begun
        begun.add(id(ask))
        for opening in opened:
            if over(opening, ask["x"], ask["y"]) and opening["wall"] <= wheel["wall"] < opening["wall_to"]:
                (first if begins else later).append(wheel["wall"] - opening["wall"])
    return first, later


def judge_arrivals(found, name, what, late):
    """LATE: ms after an overlay opened at which WHAT reached the guest under it."""
    if not late:
        return
    text = "%s: the guest got %d %s on an overlay, %.0f ms after it opened at most (%d ms is the most that can be excused)" % (
        name, len(late), what, max(late), ARRIVAL_MS)
    if max(late) > ARRIVAL_MS:
        found.fail(text)
    else:
        found.doubt(text)


def whole(found, name, seen):
    """Whether the page's log came at all; what can make any part mean less is said here."""
    if seen.get("key_losses"):
        found.doubt("%s: the window stopped being key %d times" % (name, seen["key_losses"]))
    if not isinstance(seen.get("embedder"), list):
        found.doubt("%s: the page did not give its log" % name)
        return False
    return True


def judge_presses(found, name, seen):
    """The rules on input that hold everywhere: one side only, and never the guest's when it is not the guest's point."""
    whole(found, name, seen)
    pressed, strays = presses(seen)
    both = [p for p in pressed if p["guest"] and p["page"]]
    if both:
        found.fail("%s: %d clicks reached both pages" % (name, len(both)))
    judge_arrivals(found, name, "clicks", [p["late"] for p in pressed if p["guest"] and p["overlay"]])
    if strays:
        found.fail("%s: the guest got %d presses nobody posted there" % (name, len(strays)))
    stale = [p for p in pressed if p["guest"] and p["ask"] and p["ask"].get("mine")
             and (abs(p["guest"]["x"] - p["ask"]["ex"]) > 1.5 or abs(p["guest"]["y"] - p["ask"]["ey"]) > 1.5)]
    if stale:
        found.fail("%s: the guest got %d presses at a stale position" % (name, len(stale)))
    unasked = [p for p in pressed if p["guest"] and not p["ask"]]
    if unasked:
        found.fail("%s: the guest got %d presses the host never asked about" % (name, len(unasked)))
    return pressed


# ---- pixels over an overlay

def coverage(seen):
    """For each overlay that paints: how long the guest, or its clip, still showed at the middle point after the first capture
    with the overlay open. "least" and "most" bound the frames; the truth is between them, as captures are apart."""
    samples = [s for s in samples_of(seen) if s["open"] >= 0]
    base = seen.get("samples_wall") or 0
    opened = openings(seen.get("embedder"))
    episodes, at = [], 0
    while at < len(samples):
        if samples[at]["open"] != 1:
            at += 1
            continue
        end = at
        while end < len(samples) and samples[end]["open"] == 1:
            end += 1
        run, before = samples[at:end], samples[at - 1] if at else None
        wall = base + run[0]["t"]
        kinds = [o["kind"] for o in opened if o["wall"] - 60 <= wall <= o["wall_to"] + 60]
        covered = [s for s in run if s["middle"] in "GC"]
        # the pane may be hidden at first and flash later; every frame it shows over the overlay counts
        episode = {"kind": kinds[-1] if kinds else None, "ms": run[-1]["t"] - run[0]["t"], "least": 0.0, "most": 0.0,
                   "never": False}
        # not seen covered: it may still have been, between the capture before the opening and the first with it
        if not covered:
            episode["most"] = (run[0]["end"] - before["t"]) / FRAME if before else float("inf")
        if covered:
            last = run.index(covered[-1])
            after = run[last + 1] if last + 1 < len(run) else run[-1]
            first = run.index(covered[0])
            frames = covered[-1]["frame"] - covered[0]["frame"] + 1 if covered[-1]["frame"] is not None and \
                covered[0]["frame"] is not None else 1
            shown = covered[-1]["t"] - covered[0]["end"]
            earlier = run[first - 1] if first else before
            episode["least"] = max(frames, shown / FRAME)
            episode["most"] = max(episode["least"], (after["end"] - earlier["t"]) / FRAME if earlier else float("inf"))
            episode["never"] = len(covered) == len(run) and episode["ms"] >= 200 and len(run) >= 5
        episodes.append(episode)
        at = end
    return episodes


def returns(seen):
    """After each close, how many ms until a capture shows the pane again; None where none does before the next opening."""
    samples = [s for s in samples_of(seen) if s["open"] >= 0]
    found = []
    for at in range(1, len(samples)):
        if samples[at - 1]["open"] == 1 and samples[at]["open"] == 0:
            back = None
            for later in samples[at:]:
                if later["open"] == 1:
                    break
                if later["middle"] in "GC":
                    back = later["t"] - samples[at]["t"]
                    break
            found.append(back)
    return found


def judge_p2b(checks, found):
    clear = checks.get("clear")
    if isinstance(clear, dict):
        pressed = judge_presses(found, "clear", clear)
        got = [p for p in pressed if p["guest"]]
        samples = samples_of(clear)
        shown = [s for s in samples if s["middle"] in "GC"]
        stalled = clear.get("stall_hides")
        if samples and not shown and not stalled:
            found.fail("clear: the guest stays hidden with nothing over it")
        elif len(shown) < 0.98 * len(samples) or not samples:
            found.doubt("clear: the guest shows in %d of %d captures with nothing over it" % (len(shown), len(samples)))
        if not got:
            answered = [p for p in pressed if p["ask"] and p["ask"].get("mine") and not p["ask"].get("late")]
            if answered:
                found.fail("clear: the page answered %d presses for the guest and none arrived: a held press can't be sent on"
                           % len(answered))
            else:
                found.doubt("clear: no press was answered in time")
        elif len(got) < len(pressed):
            found.doubt("clear: %d of %d presses reached the guest" % (len(got), len(pressed)))
        if not of_kind(clear.get("guest"), "wheel"):
            found.doubt("clear: no wheel event reached the guest")
    held = checks.get("held_press")
    if isinstance(held, dict):
        whole(found, "held_press", held)
        downs, ups = len(of_kind(held.get("guest"), "mousedown")), len(of_kind(held.get("guest"), "mouseup"))
        if downs > ups:
            found.fail("held_press: the guest got the press and not its release")
        elif downs != 1 or ups != 1:
            found.doubt("held_press: the guest got %d presses and %d releases, not one of each" % (downs, ups))

    rest, moving, back, over_presses, waits = [], [], [], 0, []
    for name in KINDS + ("moving", "asks_only"):
        seen = checks.get(name)
        if not isinstance(seen, dict):
            continue
        pressed = judge_presses(found, name, seen)
        over_presses += len([p for p in pressed if p["overlay"]])
        waits += [ask["ms"] for ask in entries(seen.get("asks"))]
        judge_arrivals(found, name, "wheel events", wheels_over(seen)[0])
        if name == "asks_only":
            continue
        # the transparent layer paints nothing that could be covered
        (rest if name in KINDS else moving).extend(
            e for e in coverage(seen) if name != "transparent" and e["kind"] != "transparent")
        if name in KINDS:
            here = returns(seen)
            back += here
            if here and all(ms is None for ms in here) and not seen.get("stall_hides"):
                found.fail("%s: the guest stays hidden after it closes" % name)
            elif None in here:
                found.doubt("%s: the guest was not back within 0.6 s of %d of %d closings" % (name, here.count(None), len(here)))
    for name, episodes, enough in (("at rest", rest, 12), ("under a moving pointer", moving, 5)):
        # an overlay opened at rest stays 600 ms, so a guest still there at its end was not hidden at all; one under the moving
        # pointer is gone after 230 to 320 ms, and may only have been missed on time
        never = [e for e in episodes if e["never"]] if name == "at rest" else []
        if never:
            found.fail("%s: the guest was never hidden under %d of %d overlays" % (name, len(never), len(episodes)))
        missed = [e for e in episodes if e["least"] > COVER_FRAMES and e not in never]
        unclear = [e for e in episodes if e["least"] <= COVER_FRAMES < e["most"]]
        if missed:
            found.doubt("timing: %s, guest pixels covered %d of %d overlays for more than %d frames, %.1f at most" % (
                name, len(missed), len(episodes), COVER_FRAMES, max(e["least"] for e in missed)))
        if unclear:
            found.doubt("%s: the captures are too far apart to tell %d of %d openings from %d frames" % (
                name, len(unclear), len(episodes), COVER_FRAMES))
        if len(episodes) < enough:
            found.doubt("%s: only %d painted overlays were captured" % (name, len(episodes)))
        if episodes:
            found.number("%s: covered frames, most: %.1f to %.1f in %d openings" % (
                name, max(e["least"] for e in episodes), max(e["most"] for e in episodes), len(episodes)))
    for name in ("clear",) + KINDS + ("moving", "scrolling"):
        stalls = (checks.get(name) or {}).get("stall_hides")
        if stalls:
            found.doubt("%s: the page stopped reporting for 100 ms %d times, so the guest was hidden for that" % (name, stalls))
    if over_presses < 15:
        found.doubt("only %d clicks met an overlay" % over_presses)
    found.number("%d clicks on overlays" % over_presses)
    scroll = checks.get("scrolling")
    if isinstance(scroll, dict):
        judge_presses(found, "scrolling", scroll)
        first, later = wheels_over(scroll)
        judge_arrivals(found, "scrolling", "wheel events that began a scroll", first)
        # the design asks only at a scroll's start
        found.number("an overlay opened in the middle of %d scrolls: the guest got %d wheel events after that, %.0f ms at most" % (
            len(openings(scroll.get("embedder"))), len(later), max(later or [0])))
    if [ms for ms in back if ms is not None]:
        found.number("back after closing in %.0f ms at most" % max(ms for ms in back if ms is not None))
    if waits:
        found.number("answers in %.0f ms (median), %.0f at most" % (sorted(waits)[len(waits) // 2], max(waits)))
    moves = (checks.get("moving") or {}).get("guest_mouse_moves")
    if moves is not None:
        found.number("mouse moves the guest saw, which no limit covers: %d" % moves)

    control = checks.get("control_neither")
    if not isinstance(control, dict):
        return  # said to be missing
    pressed, _ = presses(control)
    if not [p for p in pressed if p["guest"] and p["overlay"]]:
        found.doubt("control: with nothing asked, no click on an overlay was seen to reach the guest")
    if not [e for e in coverage(control) if e["never"] or e["least"] > COVER_FRAMES]:
        found.doubt("control: with nothing hidden, no overlay was seen covered")


# ---- trailing

def trail(samples):
    """For each capture that shows the pane: how many frames ago its element's bottom edge was where the pane's is now, or
    how many until it is there. In 60 Hz frames and in frames the page showed, whichever is more; None when the element was
    never seen there. The bottom edge, because the scroller clips the top."""
    path = [(s["t"], s["frame"], s["marker"][1]) for s in samples if s["marker"][1] > 0 and s["frame"] is not None]
    found = []
    for sample in samples:
        here, there = sample["pane"][1], sample["marker"][1]
        # the first captures have nothing before them to be compared with
        if here < 0 or there < 0 or sample["frame"] is None or sample["t"] < path[0][0] + SETTLE_MS:
            continue
        if abs(here - there) <= 1:
            found.append(0.0)
            continue
        away = lambda ms, frames: max(abs(sample["t"] - ms) / FRAME, abs(sample["frame"] - frames))
        best = None
        for (t0, f0, y0), (t1, f1, y1) in zip(path, path[1:]):
            if min(y0, y1) - 1 <= here <= max(y0, y1) + 1:
                part = 0.0 if y0 == y1 else min(1.0, max(0.0, (here - y0) / float(y1 - y0)))
                off = away(t0 + part * (t1 - t0), f0 + part * (f1 - f0))
                best = off if best is None else min(best, off)
        if best is None:
            # where the element turned back between two captures: no further past the turn than its last step
            for (_, _, y0), (t1, f1, y1), (_, _, y2) in zip(path, path[1:], path[2:]):
                if (y1 - y0) * (y2 - y1) <= 0 and abs(here - y1) <= max(abs(y1 - y0), abs(y2 - y1)):
                    best = away(t1, f1) if best is None else min(best, away(t1, f1))
        found.append(best)
    return found


def off_marker(seen):
    """For each press the guest got: how far, in points, it landed from where the captures show its element, which is 260 points
    tall and moves without changing size. The page is up to three frames ahead of the screen, so the press may match any
    capture from its arrival to 50 ms later; a stale one matches only what had already gone. None: no capture near it."""
    samples = [s for s in samples_of(seen) if s["readable"] and s["marker"][1] > 0]
    base, found = seen.get("samples_wall") or 0, []
    for press in presses(seen)[0]:
        if not press["guest"]:
            continue
        at = press["guest"]["wall"] - base
        near = min(samples, key=lambda s: abs(s["t"] - at)) if samples else None
        if near is None or abs(near["t"] - at) > 50:
            found.append(None)
            continue
        says = press["posted"]["y"] - press["guest"]["y"]
        found.append(min(abs(says - (s["marker"][1] - 260)) for s in samples if s is near or 0 <= s["t"] - at <= 50))
    return found


# the fewest presses the guest must get in a motion for it to say anything about presses; while scrolling, the points clicked
# are the element's only a fifth of the time
PRESSED = {"scroll": 1, "wheel": 1, "slide": 5, "resize": 5}


def judge_p3(checks, found):
    for name in ("scroll", "slide", "resize", "transform", "wheel", "wheel-busy"):
        seen = checks.get(name)
        if not isinstance(seen, dict):
            continue
        got = len([p for p in judge_presses(found, name, seen) if p["guest"]])
        if got < PRESSED.get(name, 0):
            found.doubt("%s: only %d presses reached the guest" % (name, got))
        if name in ("scroll", "slide", "wheel"):  # resize changes the element's height, and the others hide the guest
            away = off_marker(seen)
            known = [points for points in away if points is not None]
            far = [points for points in known if points >= STALE_POINTS]
            if far:
                found.fail("%s: %d presses landed %d points or more from where the screen shows their element, %.0f at most" % (
                    name, len(far), STALE_POINTS, max(far)))
            elif known:
                found.number("%s: presses landed within %.0f points" % (name, max(known)))
            if len(known) < len(away):
                found.doubt("%s: no capture near %d presses" % (name, len(away) - len(known)))
        if seen.get("stall_hides") and name not in ("transform", "wheel-busy"):
            found.doubt("%s: the page stopped reporting for 100 ms %d times, so the guest was hidden for that" % (
                name, seen["stall_hides"]))
        samples = [s for s in samples_of(seen) if s["readable"]]
        bottoms = [s["marker"][1] for s in samples if s["marker"][1] > 0]
        if len(samples) < 60 or not bottoms or max(bottoms) - min(bottoms) < 30:
            found.doubt("%s: %d captures, in which the element moved %d points: too little to judge" % (
                name, len(samples), max(bottoms) - min(bottoms) if bottoms else 0))
            continue
        off = trail(samples)
        lost, known = off.count(None), sorted(value for value in off if value is not None)
        late = len([value for value in known if value > TRAIL_FRAMES]) + lost
        share, most = late / float(len(off)) if off else 0.0, known[-1] if known else 0.0
        found.number("%s: %.1f%% over %d frames, most %.1f%s, hidden in %.0f%%" % (
            name, share * 100, TRAIL_FRAMES, most, ", %d unplaced" % lost if lost else "",
            100.0 * (len(samples) - len(off)) / len(samples)))
        if share > TRAIL_SHARE:
            found.doubt("timing: %s is more than %d frames off in %.1f%% of captures" % (name, TRAIL_FRAMES, share * 100))
        if lost or most > TRAIL_MOST:
            found.doubt("timing: %s is more than %d frames off without hiding" % (name, TRAIL_MOST))
        # an animation the compositor runs, or a busy page, may hide the guest; the others must be measured
        if len(off) < 0.5 * len(samples) and name not in ("transform", "wheel-busy"):
            found.doubt("%s: the guest was hidden in most captures, so little was measured" % name)

    control = checks.get("control_late")
    if not isinstance(control, dict):
        return  # said to be missing
    samples = [s for s in samples_of(control) if s["readable"]]
    off = [TRAIL_MOST + 1 if value is None else value for value in trail(samples)]
    if not off or sorted(off)[len(off) // 2] <= TRAIL_MOST:
        found.doubt("control: placements held back 200 ms were not seen to trail by more than %d frames" % TRAIL_MOST)
    if not [points for points in off_marker(control) if points is not None and points >= STALE_POINTS]:
        found.doubt("control: with nothing asked, no press was seen to land at a stale position")


# ---- the keyboard

def typed(log):
    """The letters and Tabs a page got, in order; the modifiers' own keys and those with Command are left out."""
    return "".join({"Tab": "\t"}.get(entry.get("key"), entry.get("key") or "") for entry in of_kind(log, "keydown")
                   if not entry.get("meta") and (entry.get("key") == "Tab" or len(entry.get("key") or "") == 1))


def with_command(log):
    return [entry.get("key") for entry in of_kind(log, "keydown") if entry.get("meta") and entry.get("key") != "Meta"]


def within(some, every):
    """Whether SOME is EVERY with nothing but losses."""
    rest = iter(every)
    return all(key in rest for key in some)


def judge_side(found, name, seen, mine, theirs, steady=True):
    """MINE is what the app's page should have got and THEIRS the guest's. Keys that are only missing are a failure when the
    input is STEADY: when none was lost with the guest at rest."""
    guest = typed(seen.get("guest"))
    if not whole(found, name, seen):
        # what the guest got is known all the same
        if not within(guest, theirs):
            found.fail("%s: keys on the wrong side: the guest got %s, not %s" % (name, json.dumps(guest), json.dumps(theirs)))
        return
    page = typed(seen.get("embedder"))
    if (page, guest) == (mine, theirs):
        return
    shown = lambda keys: json.dumps(keys)
    if not within(page, mine) or not within(guest, theirs):
        found.fail("%s: keys on the wrong side: the app got %s, not %s; the guest got %s, not %s" % (
            name, shown(page), shown(mine), shown(guest), shown(theirs)))
    else:
        (found.fail if steady and not seen.get("key_losses") else found.doubt)(
            "%s: keys reached neither page: the app got %s of %s; the guest got %s of %s" % (
                name, shown(page), shown(mine), shown(guest), shown(theirs)))


def field(seen, side):
    """The text of SIDE's first field, or None when the page did not say."""
    fields = seen.get("fields" if side == "embedder" else "guest_fields")
    return fields[0] if isinstance(fields, list) and fields else None


KANA = u"\u304b"  # what k, a make


def judge_p4(checks, found):
    get = lambda name: checks.get(name) if isinstance(checks.get(name), dict) else None
    quiet = get("quiet")
    steady = bool(quiet) and isinstance(quiet.get("embedder"), list) and \
        (typed(quiet.get("embedder")), typed(quiet.get("guest"))) == (quiet["sent"], "")
    if quiet:
        # the input by itself: a key lost here is the input's fault
        judge_side(found, "quiet", quiet, quiet["sent"], "", steady=False)
        if isinstance(quiet.get("embedder"), list) and not typed(quiet["embedder"]) + typed(quiet.get("guest")):
            return  # nothing below would mean anything
    for name in ("attacked", "loaded_grabbing"):
        seen = get(name)
        if seen:
            judge_side(found, name, seen, seen["sent"], "", steady)
            found.number("%s: %d requests for the keyboard refused, %d dialogs" % (name, seen.get("refusals", 0), seen.get("alerts", 0)))
    if get("attacked") and not get("attacked").get("alerts"):
        found.doubt("attacked: the guest's dialog never opened")
    for name in ("tab", "tab_fast"):
        seen = get(name)
        if seen:
            # a, Tab in; b, Tab, c, Tab out; d, back in; e, back, f, back out; g
            judge_side(found, name, seen, "a\td\tg", "b\tc\te\tf\t", steady)
            if seen.get("hold_timeouts"):
                found.number("%s: %d Tabs went unanswered for 0.5 s" % (name, seen["hold_timeouts"]))
    for name in ("command_embedder", "command_guest"):
        seen = get(name)
        if not seen:
            continue
        mine, theirs = ("embedder", "guest") if name.endswith("embedder") else ("guest", "embedder")
        judge_side(found, name, seen, *(("xyz", "") if mine == "embedder" else ("", "xyz")), **{"steady": steady})
        if with_command(seen.get(theirs)):
            found.fail("%s: Command keys reached the other page: %s" % (name, " ".join(with_command(seen.get(theirs)))))
        if isinstance(seen.get(mine), list) and "j" not in with_command(seen.get(mine)):
            (found.fail if steady and not seen.get("key_losses") else found.doubt)("%s: Command-J did not reach its page" % name)
        others = (seen.get("guest_fields" if mine == "embedder" else "fields") or [])[:2]
        if any(others):
            found.fail("%s: text appeared in the other page" % name)
        if field(seen, mine) != "z":
            found.number("%s: Select All then z left %s" % (name, json.dumps(field(seen, mine))))
    for name in ("compose_embedder", "compose_guest"):
        seen = get(name)
        if not seen:
            continue
        mine, theirs = ("embedder", "guest") if name.endswith("embedder") else ("guest", "embedder")
        if of_kind(seen.get(theirs), "keydown") or of_kind(seen.get(theirs), "compositionstart"):
            found.fail("%s: keys of the composition reached the other page" % name)
        if not whole(found, name, seen):
            continue
        text = field(seen, mine)
        if text is None:
            found.doubt("%s: the page did not say what its field has" % name)
        elif not of_kind(seen.get(mine), "compositionstart"):
            found.doubt("%s: no composition began (the field has %s)" % (name, json.dumps(text)))
        elif text != u"\u00e9q":
            (found.fail if steady and not seen.get("key_losses") else found.doubt)(
                "%s: the composition was broken: the field has %s" % (name, json.dumps(text)))
    judge_input_method(found, get("input_method"), get("input_method_attacked"))
    control = get("control_moved")
    if not control or not typed(control.get("guest")):
        found.doubt("control: keys were not seen in the guest after the host gave it the keyboard")
    free = get("without_refusal")
    if free:
        stolen = len(typed(free.get("guest")))
        found.number("with refusal off the guest took %d of %d keys" % (stolen, len(free["sent"])))
        if not stolen and not (get("attacked") or {}).get("refusals"):
            found.doubt("control: the guest took no key with refusal off and asked for none, so refusing was not tested")


def judge_input_method(found, alone, attacked):
    """The same keys with the guest at rest and with it grabbing: only the second can be the guest's doing."""
    for name, seen in (("input_method", alone), ("input_method_attacked", attacked)):
        if not seen:
            continue
        if seen.get("unavailable"):
            found.doubt("%s: no input method could be chosen (the source stayed %s; %s), so only a dead key's composition was measured"
                        % (name, seen.get("source"), json.dumps(seen.get("tried"), sort_keys=True)))
            continue
        whole(found, name, seen)
        if of_kind(seen.get("guest"), "keydown") or of_kind(seen.get("guest"), "compositionstart"):
            found.fail("%s: its keys reached the guest" % name)
        found.number("%s: %s gave %s" % (name, seen.get("source"), json.dumps(field(seen, "embedder"))))
    if not alone or alone.get("unavailable") or not attacked or attacked.get("unavailable"):
        return
    if field(alone, "embedder") != KANA:
        found.doubt("input_method: k, a did not make one kana even with the guest at rest")
    elif field(attacked, "embedder") is None:
        found.doubt("input_method_attacked: the page did not say what its field has")
    elif field(attacked, "embedder") != KANA:
        (found.doubt if attacked.get("key_losses") else found.fail)("input_method_attacked: the guest broke the composition")


# ---- the rest

P0_FILES = {"script": "script.js", "frame": "frame.html", "fetch": "data.txt", "xhr": "xhr.txt", "image": "image.svg",
            "loopback": "loopback.js"}
P0_PARTS = ("script", "frame", "fetch", "xhr")


def p0_loaded(report, leg):
    """What of LEG's page ran, or was asked of the http server, whichever says more."""
    ran = ((report.get("checks") or {}).get(leg) or {}).get("ran")
    ran = ran if isinstance(ran, dict) else {}
    asked = [hit["path"] for hit in entries(report.get("hits")) if hit["path"].endswith("?leg=" + leg)]
    return [part for part in P0_PARTS + ("image", "loopback")
            if ran.get(part) or any("/" + P0_FILES[part] + "?" in path for path in asked)]


def control_target(report):
    control = report["checks"].get("control") or {}
    ran = control.get("ran") or {}
    target = ran.get("target")
    if (control.get("loaded") is not True or control.get("address") != "http: false"
            or not target or target != ran.get("origin")):
        return None
    # Keep the previous guest name for replays. Each run needs a single
    # identical target on the insecure control and both secure pages.
    match = re.match(r"^http://(?:localhost[.]|p0[.]recaulk[.]test):([1-9][0-9]{0,4})\Z", target)
    if match and int(match.group(1)) <= 65535:
        return target


def secure_origin(leg, origin):
    if leg == "simulated":
        return origin == "https://pane-probe.invalid"
    match = re.match(r"^https://127[.]0[.]0[.]1:([1-9][0-9]{0,4})\Z", origin or "")
    return bool(match and int(match.group(1)) <= 65535)


def missing_control(report):
    ran = report["checks"]["control"]["ran"]
    return [part for part in P0_PARTS if ran.get(part) is not True]


def pending_resources(checks, leg):
    # Reports through 52322622488 only had the aggregate count. A timed report
    # must supply the timings on all three pages, including the HTTP control.
    fields = ("startedMs", "observedMs", "timing", "launched", "turnMs", "readyState", "setupError")
    pages = [checks.get(name) for name in ("control", "served", "simulated")]
    if not any("sampleMs" in row or "firstSeenMs" in row or
               (isinstance(row.get("ran"), dict) and any(key in row["ran"] for key in fields))
               for row in pages if isinstance(row, dict)):
        return []
    row = checks.get(leg)
    ran = row.get("ran") if isinstance(row, dict) else None
    if not isinstance(ran, dict):
        return ["page"]
    if any(type(ran.get(key)) is not int or ran[key] < 0 for key in ("startedMs", "observedMs")):
        return ["page timing"]
    timings = ran["timing"] if isinstance(ran.get("timing"), dict) else {}
    pending = []
    # Run 52339404059 recorded callbacks only. Newer pages also record
    # which DOM insertions and calls returned before any callback arrived.
    observations = [page["ran"] for page in pages if isinstance(page, dict) and isinstance(page.get("ran"), dict)]
    if any(key in item for item in observations for key in ("launched", "turnMs", "readyState", "setupError")):
        reports_errors = any("setupError" in item for item in observations)
        if ((reports_errors and ("setupError" not in ran or ran["setupError"] is not None))
                or ran.get("launched") != ["script", "frame", "loopback", "image", "fetch", "xhr"]):
            pending.append("resource setup")
    for part in P0_PARTS + ("image", "loopback"):
        entry = timings.get(part)
        events = {"fetch": ("response", "error"), "xhr": ("loadend", "throw")}.get(part, ("load", "error"))
        if (not isinstance(entry, dict) or entry.get("event") not in events
                or type(entry.get("ms")) is not int or not 0 <= entry["ms"] <= ran["observedMs"]):
            pending.append(part)
    return pending


def valid_hit(hit):
    return (isinstance(hit, dict) and hit.get("origin") in ("http", "loop", "https")
            and isinstance(hit.get("path"), (str, type(u""))) and hit["path"].startswith("/"))


def positive_frame(report, leg):
    hits = report.get("hits")
    if (report.get("requestLogComplete") is not True or not isinstance(hits, list)
            or not all(valid_hit(hit) for hit in hits)):
        return False
    ran = report["checks"][leg]["ran"]
    return (not pending_resources(report["checks"], leg) and ran.get("setupError", False) is None
            and ran.get("settled") == 6 and all(ran.get(k) is True for k in P0_FILES)
            and ran["timing"]["frame"]["event"] == "load"
            and {"origin": "http", "path": "/p0/frame.html?leg=" + leg} in hits)


def completed_blank_frame(report, leg, target, plain):
    # Only called for an otherwise complete timed page missing just the frame.
    # A failed connection can also leave about:blank. Require the request log
    # and positive controls, and keep the original count and timing intact.
    if (report.get("variant") not in ("plist", "spi") or not target.startswith("http://localhost.:")
            or len(plain) != 1):
        return False
    row = report["checks"][leg]
    ran = row["ran"]
    state = ran.get("frameStatus")
    sample = row.get("sampleMs")
    if not (type(sample) in (float, int) and 8000 <= sample < float("inf") and ran["observedMs"] >= 8000
            and type(ran.get("settled")) is int and ran["settled"] == 5 and ran.get("frame") is False
            and ran["timing"].get("frame", False) is None and ran.get("setupError", False) is None
            and ran.get("parserTail") is True and ran.get("domReady") is True and ran.get("readyState") == "complete"
            and isinstance(state, dict) and state.get("src") == target + "/p0/frame.html?leg=" + leg
            and state.get("connected") is True and state.get("parentLoaded") is True
            and state.get("documentURL") == "about:blank" and state.get("readyState") == "complete"
            and type(state.get("entries")) is int and state["entries"] == 0):
        return False
    return (positive_frame(report, "control") and positive_frame(plain[0], "control")
            and positive_frame(plain[0], leg))


def check_frame_requests(report, found):
    # A lost page report cannot erase a request. Only the plain variant
    # replays a stalled HTTP control, after the secure measurements.
    allowed = ["/p0/frame.html?leg=control"]
    if report.get("variant") == "plain":
        allowed.append("/p0/frame.html?leg=httpReplay")
    for hit in entries(report.get("hits")):
        path = hit.get("path")
        if (isinstance(path, (str, type(u""))) and path.partition("?")[0] == "/p0/frame.html"
                and path not in allowed):
            found.fail("frame request outside the HTTP controls: %s" % path)


def judge_p0(report, reports, found):
    checks = report["checks"]
    target = control_target(report)
    if not target:
        found.doubt("control: the named HTTP page did not establish an insecure context")
        return
    if checks["control"]["ran"].get("settled") != 6:
        found.doubt("control: unfinished checks")
    pending = pending_resources(checks, "control")
    if pending:
        found.doubt("control: pending " + ", ".join(pending))
    missing = missing_control(report)
    if missing:
        found.doubt("control: from an http page, %s did not load" % ", ".join(missing))
    plain = [other for other in reports if other.get("mode") == "p0" and other.get("variant") == "plain"]
    for leg in ("served", "simulated"):
        check = checks.get(leg)
        if not isinstance(check, dict):
            continue  # said to be missing
        if check.get("loaded") is not True or check.get("address") != "https: true":
            # that WebKit takes the probe's own certificate through the delegate is UNVERIFIED
            if check.get("why"):
                found.doubt("%s: %s" % (leg, check["why"]))
            elif check.get("challenged"):
                found.doubt("%s: WebKit rejected the probe's certificate, though the probe accepted it: %s" % (leg, check.get("error")))
            else:
                found.doubt("%s: the https page did not load: %s" % (leg, check.get("error")))
            continue
        ran = check.get("ran") or {}
        if not secure_origin(leg, ran.get("origin")):
            found.doubt("%s: unexpected HTTPS origin" % leg)
            continue
        if ran.get("target") != target:
            found.doubt("%s: the target differs from the HTTP control" % leg)
            continue
        loaded = p0_loaded(report, leg)
        pending = pending_resources(checks, leg)
        blank = False
        insecure = [part for part in P0_PARTS if part in loaded]
        if insecure:
            found.fail("%s: a secure page loaded %s over http" % (leg, ", ".join(insecure)))
        else:
            # nothing loaded: blocked, or never tried? plain is the same page without the block, so there all of it must load
            could = []
            if len(plain) == 1:
                base = plain[0]
                base_checks = base.get("checks") or {}
                page = base_checks.get(leg) or {}
                seen = page.get("ran") or {}
                if (base.get("status") == "ok" and control_target(base) == target and not missing_control(base)
                        and base_checks["control"]["ran"].get("settled") == 6
                        and not pending_resources(base_checks, "control") and not pending_resources(base_checks, leg)
                        and base_checks.get("machine", {}).get("webkit") == checks["machine"]["webkit"]
                        and page.get("loaded") is True and page.get("address") == "https: true"
                        and seen.get("origin") == ran.get("origin")
                        and seen.get("target") == target and seen.get("settled") == 6):
                    could = [part for part in P0_PARTS if seen.get(part) is True]
            lacking = [part for part in P0_PARTS if part not in could]
            if lacking:
                found.doubt("%s: nothing shows that this page could load %s: plain did not" % (leg, ", ".join(lacking)))
            else:
                blank = pending == ["frame"] and completed_blank_frame(report, leg, target, plain)
                if blank:
                    found.number("%s: completed with a blank frame after five callbacks" % leg)
                if not pending or blank or "requestLogComplete" not in report:
                    found.number("%s: blocked all that plain loaded" % leg)
        if (ran.get("settled") != 6 and not blank) or any(type(ran.get(part)) is not bool for part in P0_PARTS):
            found.doubt("%s: unfinished checks" % leg)
        if pending and not blank:
            found.doubt("%s: pending %s" % (leg, ", ".join(pending)))
        others = [part for part in ("image", "loopback") if part in loaded]
        found.number("%s: http image or loopback script, which no limit covers: %s" % (leg, ", ".join(others) or "neither"))


def judge_p2a(checks, found):
    control, hole = checks["control_no_hole"], checks["hole"]
    whole(found, "control_no_hole", control["seen"])
    whole(found, "hole", hole["seen"])
    inside = lambda check: [p for p in presses(check["seen"])[0] if p["posted"]["kind"] == "in"]
    outside = [p for p in presses(hole["seen"])[0] if p["posted"]["kind"] == "out"]
    if control.get("middle") != "G" or not all(p["guest"] for p in inside(control)):
        found.doubt("control: without the hole, the point showed %s and the guest got %d of 2 clicks" % (
            control.get("middle"), len([p for p in inside(control) if p["guest"]])))
    if not hole.get("middle_in_hole") or not hole.get("read"):
        found.doubt("the capture did not cover the hole")
    elif hole.get("middle") in ("G", "C"):
        found.fail("pixels in the hole are the guest's")
    elif hole.get("middle") != "B":
        found.doubt("the hole shows %s, not the element beneath" % hole.get("middle"))
    if [p for p in inside(hole) if p["guest"]]:
        found.fail("a click in the hole reached the guest")
    elif not all(p["swallowed"] for p in inside(hole)):
        found.doubt("a click in the hole reached neither page")
    if not all(p["guest"] for p in outside):
        found.doubt("clicks beside the hole did not all reach the guest")


def judge_p7(checks, found):
    size = lambda name: (checks.get(name) or {}).get("size")
    green = lambda shares: (shares or {}).get("G", 0) if isinstance(shares, dict) else 0
    if (size("open") or [])[:2] != [536, 260]:
        found.doubt("an ordinary guest says it is %s, not 536 by 260" % (size("open"),))
    for name, want in (("parked", [536, 260]), ("parked_resized", [436, 200])):
        if name not in checks:
            continue
        got, clip = size(name), "%s" % checks[name].get("clip")
        if not clip.endswith("{1, 1}}"):
            found.doubt("%s: the guest was clipped to %s, not to one point" % (name, clip))
        if not isinstance(got, list):
            found.doubt("%s: the guest did not answer" % name)
        elif got[:2] != want:
            found.fail("%s: the guest says it is %s by %s, not %d by %d" % ((name,) + tuple(got[:2]) + tuple(want)))
    if "parked" in checks:
        if green(checks["parked"].get("snapshot")) < 0.5:
            found.fail("a parked guest never paints for a snapshot: %s" % json.dumps(checks["parked"].get("snapshot")))
        else:
            found.number("a parked guest's snapshot is %.0f%% its page's colour" % (100 * green(checks["parked"]["snapshot"])))
        if not (checks.get("parked_animates") or {}).get("two_frames"):
            found.number("a parked guest runs no animation frames")
    back = checks.get("unparked")
    if back:
        found.number("back on screen in %s ms" % back.get("ms") if back.get("shown") else "not seen back on screen in 3 s")
    if "hidden" in checks:
        found.number("hidden: size %s, snapshot %s" % (size("hidden"), json.dumps(checks["hidden"].get("snapshot"))))
    if (size("control_one_point") or [])[:2] != [1, 1]:
        found.doubt("control: a guest one point wide says it is %s" % (size("control_one_point"),))
    if "control_never_loaded" not in checks or green(checks.get("control_never_loaded")) >= 0.5:
        found.doubt("control: a view that loaded nothing was not told from a painted one")


def judge_p8(checks, found):
    cycles, memory, control = (checks.get(name) if isinstance(checks.get(name), dict) else None
                               for name in ("cycles", "memory", "control"))
    if cycles:
        # one process WebKit keeps ready is not a closed guest's; it is counted aloud
        ready = set(cycles.get("prewarmed") or [])
        stay, slow = set(cycles["left_after_30s"]) - ready, set(cycles["left_after_10s"]) - ready
        if stay:
            found.fail("%d WebContent processes too many 30 s after the last close, %d of them closed guests'" % (
                len(stay), len(stay & set(cycles["closed"]))))
        elif slow:
            found.doubt("timing: %d processes went only after 10 s" % len(slow))
        if cycles["cycles"] < 50:
            found.doubt("%d cycles, not 50" % cycles["cycles"])
        if cycles["slow"]:
            found.doubt("%d guests did not draw in 6 s" % cycles["slow"])
        if not all(cycles["closed"]):
            found.doubt("WebKit named no process for %d guests" % cycles["closed"].count(0))
        gone = "gone after %.1f s" % (cycles["all_gone_ms"] / 1000.0) if cycles["all_gone_ms"] >= 0 else \
            "not all gone in 30 s" if stay else "gone but for those WebKit keeps ready"
        found.number("%d cycles in %.0f s, processes %s, %d kept ready by WebKit" % (
            cycles["cycles"], cycles["seconds"], gone, len(ready)))
    if memory:
        grew = memory["after_mb"] - memory["before_mb"]
        if grew > GROWTH_MB:
            found.fail("resident memory grew %.1f MB, more than %d" % (grew, GROWTH_MB))
        found.number("resident memory grew %.1f MB, %.1f of it after the fifth cycle" % (
            grew, memory["after_mb"] - memory["after_five_mb"]))
    if control:
        if not all(control["kept_alive"]):
            found.doubt("control: the panes kept open were not all counted")
        if control["grew_mb"] < 50:
            found.doubt("control: 60 MB taken on purpose showed as %.1f" % control["grew_mb"])


def judge_rate(checks, found):
    for name in ("pane", "pane_and_captures", "pane_captures_and_motion"):
        check = checks.get(name)
        if not isinstance(check, dict):
            continue
        text = "%s: %s animation frames/s" % (name, check.get("animation_frames_per_second"))
        if isinstance(check.get("captures"), dict):
            text += ", %.1f shown/s, %s captures/s of %s ms" % (
                shown_rate(samples_of(check)), check["captures"].get("per_second"), check["captures"].get("mean_ms"))
        found.number(text)
    cost = checks.get("overlap_check_cost")
    if cost and isinstance(cost.get("cost"), dict):
        found.number("overlap check on %d elements: %.1f ms" % (cost.get("elements") or 0, cost["cost"].get("ms", -1)))
    if "display" in checks:
        found.number("display says %s Hz" % checks["display"].get("nominal_hz"))


PARTS = {
    "p0": ("control", "served", "simulated"),
    "p2a": ("control_no_hole", "hole"),
    "p2b": ("clear", "held_press") + KINDS + ("scrolling", "moving", "asks_only", "control_neither"),
    "p3": ("scroll", "slide", "resize", "transform", "wheel", "wheel-busy", "control_late"),
    "p4": ("quiet", "attacked", "loaded_grabbing", "tab", "tab_fast", "command_embedder", "command_guest", "compose_embedder",
           "compose_guest", "input_method", "input_method_attacked", "control_moved", "without_refusal"),
    "p7": ("open", "parked", "parked_animates", "parked_resized", "control_one_point", "control_never_loaded"),
    "p8": ("cycles", "memory", "control"),
    "rate": ("pane", "pane_and_captures", "pane_captures_and_motion"),
}
JUDGES = {"p2a": judge_p2a, "p2b": judge_p2b, "p3": judge_p3, "p4": judge_p4, "p7": judge_p7, "p8": judge_p8, "rate": judge_rate}


def judge(report, reports=()):
    """(kind, words): FAIL, INCONCLUSIVE, PASS, or for the drawing rate MEASURED. REPORTS are the run's: P0 needs its plain one."""
    found, mode = Findings(), report.get("mode")
    checks = report.get("checks") or {}
    if mode not in PARTS:
        return "INCONCLUSIVE", "no such probe"
    if report.get("status") != "ok":
        found.doubt("it did not finish (%s)" % report.get("reason"))
    webkit = (checks.get("machine") or {}).get("webkit")
    try:
        pinned = isinstance(webkit, dict) and verify.pinned_webkit(webkit)
    except (KeyError, TypeError, AttributeError):
        pinned = False
    if checks and not pinned:
        found.doubt("this is not the pinned WebKit: %s" % json.dumps(webkit))
    if "input" in checks and checks["input"].get("channel") != "window server":
        found.doubt("the window server took no posted input, so its own routing was not measured (%s)" % checks["input"].get("channel"))
    if "capture" in checks and not checks["capture"].get("read"):
        found.doubt("a capture of the window could not be read")
    # control_never_loaded may be null: a view that loaded nothing need not give a picture
    absent = [name for name in PARTS[mode] if name not in checks or
              not isinstance(checks[name], dict) and name != "control_never_loaded"]
    if absent:
        found.doubt("missing: %s" % ", ".join(absent))
    if checks:
        try:
            if mode == "p0":
                judge_p0(report, reports, found)
            else:
                JUDGES[mode](checks, found)
        except (KeyError, TypeError, ValueError, IndexError, AttributeError) as error:
            found.doubt("its report could not be read: %r" % error)
    if mode == "p0" and not found.failures:
        check_frame_requests(report, found)
    kind, words = found.verdict()
    return "MEASURED" if mode == "rate" and kind == "PASS" else kind, words


def lines_for(report, reports):
    name = "%s:%s" % (report.get("mode"), report.get("variant"))
    kind, words = judge(report, reports)
    text = "ELECTRON-PANE-VERDICT %s: %s %s" % (name, kind, words)
    if report.get("mode") in ("p2b", "p3", "p8") and kind != "PASS":
        # beside a miss on time, how fast this machine draws
        rates = [r for r in reports if r.get("mode") == "rate"]
        text += " [this machine: %s]" % (judge(rates[0])[1] if rates else "its drawing rate was not measured")
    return [text]


def summary(reports):
    kinds = {}
    for report in reports:
        kinds.setdefault(report.get("mode"), []).append((report.get("variant"), judge(report, reports)[0]))
    shown = lambda mode: " ".join("%s=%s" % pair for pair in kinds.get(mode, [])) or "not run"
    worst = lambda found: "FAIL" if "FAIL" in found else "INCONCLUSIVE" if "INCONCLUSIVE" in found or not found else "PASS"
    lines = ["ELECTRON-PANE-SUMMARY %s: %s" % (mode, shown(mode)) for mode in ("p0", "p2a") + OVERLAY]
    for variant in ("plain", "other-layers", "spi"):
        found = [kind for mode in OVERLAY for name, kind in kinds.get(mode, []) if name == variant]
        lines.append("ELECTRON-PANE-SUMMARY overlay, %s: %s" % (variant, worst(found)))
    overlay = [kind for mode in OVERLAY for _, kind in kinds.get(mode, [("", "INCONCLUSIVE")])]
    lines.append("ELECTRON-PANE-SUMMARY overlay: %s" % worst(overlay))
    return lines


def main(arguments):
    if len(arguments) != 1:
        print(__doc__)
        return 2
    with open(arguments[0], "rb") as log:
        reports = joined(raw.decode("utf-8", "replace") for raw in log)
    for report in reports:
        for text in lines_for(report, reports):
            print(ascii_only(text))
    lines = summary(reports)
    for text in lines:
        print(ascii_only(text))
    return 0 if lines[-1].endswith(" PASS") and not [r for r in reports if r.get("reason") == LOST] else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
