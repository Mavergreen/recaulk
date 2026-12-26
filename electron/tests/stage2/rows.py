# platform: host-agnostic -- python3 off the guest; python 2.7 in it
# spec: electron/tests/stage2/run_facts.py, verify.py -- the runs that measure what WebKit does for the Electron runtime's WKWebView
#       engine, each with its limit, and what each row must show. The programs (facts.m, p1.m, p5.m, p6.m) say what they saw and
#       judge nothing. A row is FAIL when an answer is wrong, whatever else is missing; else INCOMPLETE when a report, a check or a
#       control is missing or did not hold; else GAP when all that is missing is on the committed list allowed-gaps.json, as the log gives it;
#       else PASS. Where the design has a branch for either answer, the answer is only told
from __future__ import print_function

import collections
import io
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, os.pardir, "probes"))  # in the checkout
sys.path.insert(0, os.path.join(HERE, os.pardir))            # as built: probes/stage2
import fresh_user  # noqa: E402
import verify  # noqa: E402

MARK = "STAGE2-PROBE "
GAPS_MARK = "STAGE2-GAPS "
PART = "stage2-facts"
PIECE = 16000  # characters of a report in one line: a log is known to keep lines of 27 KB, not of 200 KB
LOST = "the log lost part of its report"

# the run, the bundle it runs in, and the seconds it may take. What could stop the design comes first; the two that need a click or a
# drag come after what needs none, so that nothing they leave on screen is under the others. f12 may have the system ask whether this app
# may know where it is, a question nothing here answers, so it is the last
RUNS = [
    ("f1", "a", 100), ("f3", "a", 45), ("leak", "a", 240), ("f16", "a", 25), ("f14", "a", 25),
    ("p1-write", "a", 50), ("p1-other", "b", 50), ("p1-again", "a", 35), ("p1-clear", "a", 50), ("p1-after", "a", 35),
    ("p5", "a", 40), ("p6", "a", 45),
    ("f2", "a", 75), ("f4", "a", 35), ("f5", "a", 30), ("f7", "a", 40), ("f8", "a", 30), ("f9", "a", 25), ("f10", "a", 25), ("f11", "a", 25),
    ("f13", "a", 25), ("f15", "a", 60), ("f6", "a", 130), ("f12", "a", 60),
]
EVENTS = ("beforeunload", "visibilitychange", "pagehide", "unload")
CLOSINGS = ("navigate-same", "navigate-other", "reload", "close")
STATES = ("fullscreen", "pointer_lock", "popup")
FRAMES = ("main", "same_origin", "other_origin", "srcdoc", "about_blank", "opaque", "data")
KINDS = ("cookie", "local_storage", "indexed_db", "caches", "service_worker", "credentials")
STORES = ("default", "persist:one", "persist:two")
# what is told of two frames with one address and one origin: when it holds, and when it does not
TWINS = (
    ("bound_alike", "they look the same to the host", "they look different to the host"),
    ("replay_accepted", "a token of one from the other is accepted by address and origin", "a token of one from the other is refused by address and origin"),
    ("replies_own", "a reply reaches its own", "a reply reaches the other"),
    ("scripts_own", "a script run in one stays there", "a script run in one is seen in the other"),
    ("told_by_asking", "asking its frame tells who sent a message", "asking its frame does not tell who sent a message"),
    ("told_after_leaving", "and still does once one has gone to another page", "and does not once one has gone to another page"),
)
QUICK = 100  # ms from a drag's entering to its drop: sooner than a person's hand. How many were is only told
SCHEME = "eapp://bundle"
PRIVILEGES = ("secure", "fetch", "push_state", "cookie", "local_storage", "indexed_db", "subtle", "websocket")


def allowed_gaps():
    """{row: [the reasons for which it may be left unmeasured]}, fixed before a dispatch."""
    try:
        with io.open(os.path.join(HERE, "allowed-gaps.json"), encoding="utf-8") as listed:
            return json.load(listed)
    except EnvironmentError:
        return {}


GAPS = allowed_gaps()


def gaps_line(gaps):
    """GAPS as a line for the log, so that a log judged later is judged by the list it ran with."""
    return "%s%s|" % (GAPS_MARK, json.dumps(gaps, sort_keys=True))


def listed_gaps(lines):
    """The one whole list in a log's LINES, or None."""
    said = [line.split(GAPS_MARK, 1)[1].rstrip("\r\n") for line in lines if GAPS_MARK in line]
    if len(said) != 1 or not said[0].endswith("|"):
        return None
    try:
        gaps = json.loads(said[0][:-1])
    except ValueError:
        return None
    return gaps if isinstance(gaps, dict) and all(isinstance(reasons, list) for reasons in gaps.values()) else None


# ---- a report in the log

def pieces(report):
    """REPORT as lines for the log. Each names its run, its number and how many there are, and ends in "|", so that one the log cut
    or lost is known."""
    text = json.dumps(report, sort_keys=True, separators=(",", ":"))
    parts = [text[at:at + PIECE] for at in range(0, len(text), PIECE)]
    return ["%s%s %d/%d %s|" % (MARK, report["run"], n + 1, len(parts), part) for n, part in enumerate(parts)]


def joined(lines):
    """{run: [its reports]}, from a log's LINES. One with a piece cut or lost is kept as one that did not finish."""
    found, open_ = collections.OrderedDict(), collections.OrderedDict()

    def close(name):
        parts, count = open_.pop(name)
        try:
            if sorted(parts) != list(range(1, count + 1)):
                raise ValueError
            report = json.loads("".join(parts[n] for n in range(1, count + 1)))
            if not isinstance(report, dict) or report.get("run") != name:
                raise ValueError
        except ValueError:
            report = {"run": name, "status": "incomplete", "reason": LOST, "checks": {}, "lost": True}
        found.setdefault(name, []).append(report)

    for line in lines:
        if MARK not in line:
            continue
        words = line.split(MARK, 1)[1].split(" ", 2)
        try:
            name, (at, count) = str(words[0]), [int(number) for number in words[1].split("/")]
        except (IndexError, ValueError):
            continue
        text = words[2].rstrip("\r\n") if len(words) > 2 else ""
        if name in open_ and (at in open_[name][0] or count != open_[name][1]):
            close(name)
        parts = open_.setdefault(name, ({}, count))[0]
        if text.endswith("|"):
            parts[at] = text[:-1]
        if at == count:
            close(name)
    for name in list(open_):
        close(name)
    return found


# ---- what one row was found to be

class Shape(Exception):
    """A value that no program of these writes."""


def flag(value):
    if value is not True and value is not False:
        raise Shape(value)
    return value


def number(value):
    if type(value) not in (int, float):
        raise Shape(value)
    return value


def one_of(value, *words):
    if value not in words:
        raise Shape(value)
    return value


class Findings(object):
    def __init__(self):
        self.wrong, self.doubts, self.gaps, self.notes = [], [], [], []

    def want(self, held, words):
        """A right answer, or a wrong one, which WORDS say."""
        if not held:
            self.wrong.append(words)

    def need(self, held, words):
        """What an answer rests on: a control, or enough of them."""
        if not held:
            self.doubts.append(words)

    def gap(self, words):
        """What could not be brought about, though the row's own controls ran."""
        logged, here = words in self.allowed.get(self.row, []), words in GAPS.get(self.row, [])
        if logged and not here:
            words += ", which only the log's list allows"
        (self.gaps if logged and here else self.doubts).append(words)

    def note(self, words):
        self.notes.append(words)

    def verdict(self):
        kind = "FAIL" if self.wrong else "INCOMPLETE" if self.doubts else "GAP" if self.gaps else "PASS"
        return (kind + " " + "; ".join(self.wrong + self.doubts + self.gaps + self.notes)).strip()


# Each judges one check of a report: (FINDINGS, its value, the report's other checks).

WORLDS = (("page", "the page's", ""), ("preload", "the preload's", "p"), ("private", "the private", "h"))  # and the letter of its claim


def unstarted(seen):
    """The WORLDS whose script did not get as far as its mark in a first page, before anything was run again. Such a script says
    nothing of WebKit: it may have thrown before it claimed, or after."""
    return [one for one in WORLDS if one_of(seen[one[0]], True, False, "no answer") is not True]


def started(found, seen, _):
    for name, whose, _ in unstarted(seen):
        # the log has what it threw
        found.need(False, "%s script did not start" % whose if seen[name] is False else "%s page did not say whether its script started" % whose)


def f1_order(order, checks):
    """ORDER without the claims of what did not start; and the letters there should be, but for the first script's."""
    letters = "".join(letter for _, _, letter in unstarted(checks["started"]))
    return "".join(one for one in order if one not in letters), set("Chp") - set(letters)


def f1_loads(found, orders, checks):
    for name, whose, letter in WORLDS:
        if letter and checks["started"][name] is True and orders:
            found.want(letter in "".join(orders), "%s script started, and no claim of it reached the host" % whose)
    for order, count in sorted(orders.items()):
        number(count)
        # C is the commit, p and h are the claims of the preload's and the host's own world, g is the page's first script
        kept, letters = f1_order(order, checks)
        found.want(sorted(kept) == sorted(letters | set("g")) and kept[0] == "C" and kept[-1] == "g", "%d loads went %s" % (count, order))
    found.need(sum(orders.values()) == 100, "%d of 100 loads" % sum(orders.values()))
    first = set(min("ph", key=order.find) for order in orders if "p" in order and "h" in order)
    found.note("%s of the worlds: %s" % ("both orders" if len(first) == 2 else "one order", " ".join("%s:%d" % one for one in sorted(orders.items()))))


def f1_restored(found, seen, checks):
    for order, count in sorted(seen["orders"].items()):
        kept, letters = f1_order(order, checks)
        found.want(sorted(kept) == sorted(letters) and kept[0] == "C", "%d restored pages went %s" % (count, order))
    same, cross = number(seen["same_site"]), number(seen["cross_site"])
    found.need(same >= 10, "%d pages came from the cache on a return from the same site, not 10" % same)
    found.need(sum(seen["orders"].values()) == same + cross, "%d orders of %d restored pages" % (sum(seen["orders"].values()), same + cross))


def f1_crossed(found, seen, checks):
    found.need(number(seen["loads"]) >= 1, "none of the loads had another web process than the page before")
    # WebKit may keep no page across sites, and that is no fault of the claim
    found.note("restored: %d from the same site, %d from another site, %d of them in another web process" % (
        checks["restored"]["same_site"], checks["restored"]["cross_site"], number(seen["restored"])))


def f1_refused(found, seen, _):
    found.need(flag(seen["reached"]) and seen["answer"] is None and flag(seen["preload_same_document"]),
               "the page's own claim was not seen refused beside the preload's")


def closing_cell(cell):
    flag(cell["sent"])
    one_of(cell["prompt"], "null", "answered", "threw", "not called")
    one_of(cell["post"], "before", "after", "never")
    if (cell["prompt"] == "not called") != (not cell["sent"]):
        raise Shape(cell)
    return cell


def f2_closing(found, cells, _):
    never, late, unsent, answered = [], [], [], []
    for how in CLOSINGS:
        for event in EVENTS:
            cell, name = closing_cell(cells[how][event]), "%s %s" % (how, event)
            for held, names in ((not cell["sent"], unsent), (cell["sent"] and cell["post"] == "never", never), (cell["post"] == "after", late),
                                (cell["prompt"] == "answered", answered)):
                if held:
                    names.append(name)
    for words, names in (("messages that never arrive", never), ("that arrive after the next commit", late), ("no sign of", unsent),
                         ("prompt() was answered in", answered)):
        if names:
            found.note("%s: %s" % (words, ", ".join(names)))


def f2_crossed(found, changed, _):
    found.need(flag(changed), "the page of the other site had the same web process, where nothing arrives late")


def f2_loaded(found, cell, _):
    found.need(closing_cell(cell) == {"sent": True, "prompt": "answered", "post": "before"}, "a loaded page's own calls did not arrive")


def f3_pairs(found, seen, _):
    found.need(number(seen["pairs"]) == 1000, "%d of 1000 pairs were sent" % seen["pairs"])
    if seen["pairs"] == 1000:
        found.want(number(seen["seen"]) == 2000, "%d of 2000 messages arrived" % seen["seen"])
    found.want(seen["first_wrong"] is None, "out of order from message %s" % seen["first_wrong"])


def f3_reversed(found, seen, _):
    found.need(type(seen["first_wrong"]) is int and seen["first_wrong"] == 0, "a pair sent in reverse was not seen reversed")


def drawing(seen):
    """What of SEEN is short of a page that loads, keeps time and can be drawn."""
    short = []
    if not flag(seen["loaded"]):
        short.append("no load")
    if number(seen["ticks"]) < 5:
        short.append("%d ticks of its timer" % seen["ticks"])
    picture, pdf = seen["snapshot"], seen["pdf"]
    if picture is False or number(picture["share"]) < 0.9 or picture["width"] < 100 or picture["height"] < 100:
        short.append("a snapshot of %s" % json.dumps(picture, sort_keys=True))
    if pdf is False or not pdf["header"].startswith("%PDF-") or number(pdf["bytes"]) < 500:
        short.append("a PDF of %s" % json.dumps(pdf, sort_keys=True))
    return short


def f4_windowless(found, seen, checks):
    short = drawing(seen)
    held = "windowed" in checks and not drawing(checks["windowed"])
    (found.want if held else found.need)(not short, "in no window: %s" % ", ".join(short))


def f4_windowed(found, seen, _):
    short = drawing(seen)
    found.need(not short, "in a window too: %s" % ", ".join(short))


def f5_child(found, seen, checks):
    if unstarted(checks["started"]):
        return  # what does not work in the opener says nothing of a child
    if not flag(seen["opener_bridge"]):
        found.need(False, "the opener has no bridge of its own, so its child says nothing")
        return
    for name in ("own_bridge", "own_secret", "opener"):
        found.want(flag(seen[name]), "the child has no %s" % name.replace("_", " "))


def f5_blank(found, seen, _):
    found.note("a child with no address runs %s" % ("a script" if flag(seen["scripts_ran"]) else "no script"))


def f5_denied(found, seen, _):
    found.need(flag(seen["asked"]) and flag(seen["null"]), "a denied child did not give null")


def f5_early(found, seen, _):
    """What a preload may call at document start: each answer is only told."""
    zoom, css, style = seen["zoom"], seen["css"], seen["style"]
    if seen["root"] is None and zoom is None and css is None:
        found.note("what a preload asked at document start was not heard")
        return
    found.note("at document start %s, the zoom gave %s" % ("with no document element" if seen["root"] is False else "with a document element",
                                                          "1 and then what was set" if zoom == [1, 1.5] else zoom))
    if css != "ok" or not isinstance(style, list) or len(style) != 2 or style[1] != "7px":
        found.note("insertCSS gave %s%s" % (css, ", and its style is not there: %s" % style if css == "ok" else ""))
    else:
        found.note("insertCSS holds, and its rule %s" % {"rgb(4, 5, 6)": "loses to an equal one of the page's", "rgb(1, 2, 3)": "wins over an equal one of the page's"}.get(
            style[0], "and the page's give %s" % style[0]))


def f6_time(found, seen, _):
    """getPathForFile knows a file by its time, so what WebKit says of one from 2001 is told."""
    said, own, now = seen["file"], number(seen["stat"]), number(seen["now"])
    if said is None:
        words = "does not tell its time"
    elif number(said) == own:
        words = "has its file's time" + ("" if own % 1000 else ", of whole seconds on this volume")
    elif said == own - own % 1000:
        words = "has its file's time cut to the second"
    elif abs(said - now) < 600000:
        words = "has the present time, by which getPathForFile finds nothing"
    else:
        words = "has the time %s, and its file %s" % (said, own)
    found.note("a dropped File " + words)


def f6_drops(found, seen, checks):
    dropped, right, times = number(seen["dropped"]), number(seen["found"]), [number(one) for one in seen["entered_to_drop_ms"]]
    if dropped == 0:
        # the control is then the drags that were handed to the view, of which the late ones must miss
        made = checks["simulated"]
        held = made["dropped"] >= 10 and made["found"] == made["dropped"] and made["slow_dropped"] >= 1 and made["slow_found"] == 0
        if number(seen["entered"]) or times:
            found.need(False, "%d drags entered the view, %d were let go on it, and the page saw none dropped" % (seen["entered"], len(times)))
        elif held and number(seen["posted"]) >= 1:
            found.gap("no drag arrived")
        else:
            found.need(False, "no drag arrived, and none was posted or the drags handed to the view are no control")
        return
    found.want(right >= dropped, "%d of %d drops did not find their path" % (dropped - right, dropped))
    found.need(dropped >= 50, "%d drops arrived, not 50" % dropped)
    found.need(min(number(seen["entered"]), len(times)) >= dropped, "the view counted %d drags entered and %d let go, fewer than the page's %d drops" % (
        seen["entered"], len(times), dropped))
    found.note("%d drags posted, %d entered; %d of %d let go within %d ms of entering, the slowest after %s" % (
        number(seen["posted"]), number(seen["entered"]), len([one for one in times if one <= QUICK]), len(times), QUICK, max(times) if times else "?"))


def f6_slow(found, seen, checks):
    if number(checks["drops"]["dropped"]):
        found.need(number(seen["dropped"]) >= 1 and number(seen["found"]) == 0, "a path pushed late was not missed")


def f6_simulated(found, seen, _):
    found.want(number(seen["found"]) >= number(seen["dropped"]), "%d of %d drops handed to the view did not find their path" % (
        seen["dropped"] - seen["found"], seen["dropped"]))
    found.note("handed to the view: %d of %d found, %d of %d late ones" % (seen["found"], seen["dropped"], number(seen["slow_found"]), number(seen["slow_dropped"])))


def f7_history(found, seen, _):
    enough = len(seen["before"]) >= 3
    found.need(enough, "the history had %d entries" % len(seen["before"]))
    if enough:
        found.want(seen["after"] == seen["before"], "the history came back as %s, not %s" % (seen["after"], seen["before"]))
        found.want(number(seen["at_after"]) == number(seen["at_before"]), "at entry %s, not %s" % (seen["at_after"], seen["at_before"]))


def f7_bad(found, seen, _):
    found.note("a state it cannot read %s, and leaves %d entries" % ("raises" if flag(seen["raised"]) else "gives no error", number(seen["entries"])))


def f7_reload(found, seen, _):
    found.need(len(seen["before"]) >= 3 and seen["after"] == seen["before"], "an ordinary reload did not keep the history")


def f8_back(found, seen, _):
    found.note("a page left is %skept, its script state %s" % ("" if flag(seen["persisted"]) else "not ", "too" if flag(seen["state_kept"]) else "not"))


def f8_reload(found, seen, _):
    found.need(not flag(seen["persisted"]) and not flag(seen["state_kept"]), "a reloaded page looked kept")


RAN = ("ran", "blocked")


def f9_page(found, said, _):
    found.note("eval %s in the page" % one_of(said, *RAN))


def f9_worlds(found, seen, _):
    for world in ("preload", "private"):
        found.want(one_of(seen[world], *RAN) == "ran", "eval is blocked in the %s world, and there is no branch for that" % world)


def f9_string(found, said, _):
    found.want(one_of(said, *RAN) == "ran", "a preload in a string does not run under script-src 'none'")


def f9_without(found, said, _):
    found.need(one_of(said, *RAN) == "ran", "eval did not run in a page with no policy")


def f10_image(found, said, _):
    found.note("a file: page's another image %s" % one_of(said, "shown", "failed"))


def f10_fetch(found, said, _):
    found.note("its fetch of another file %s" % one_of(said, "read", "failed"))


def f10_allowed(found, seen, _):
    found.need(seen["image"] == "shown" and seen["fetch"] == "read", "a page did not get its own image and file")


def f11_progress(found, seen, _):
    done, total = number(seen["completed"]), number(seen["total"])
    found.want(done > 0 and done == total and number(seen["steps"]) >= 1, "the progress ended at %s of %s bytes" % (done, total))
    found.note("told %s the main thread" % ("on" if flag(seen["main_thread"]) else "off"))


def f11_file(found, seen, _):
    found.need(number(seen["bytes"]) == number(seen["served"]) and seen["served"] > 0, "the file has %s of %s bytes" % (seen["bytes"], seen["served"]))


# "timed out" is the page's own answer: its clock starts only once it may ask where it is (Geolocation.cpp startRequest, by reading), so that
# is a permission too. "no answer" is the program's, when the page said nothing
PLACES = ("given", "denied", "unavailable", "timed out", "prompted", "no answer", "absent")
MAY = ("given", "timed out")


def f12_none(found, said, checks):
    one_of(said, *PLACES)
    grants = checks.get("handler_grants")
    told = isinstance(grants, dict) and grants.get("asked") is True and grants.get("geolocation") in MAY + ("unavailable",)
    # WebKit looks for a position only once it may: no position is a permission, if one was seen to give the same
    found.want(said not in MAY and not (said == "unavailable" and told), "with no handler geolocation is %s, so permission was given" % said)
    found.need(said in MAY + ("denied", "prompted"), "with no handler geolocation is %s" % said)
    if said == "prompted":
        found.note("with no handler WebKit asks the person itself")


def f12_denies(found, seen, _):
    said = one_of(seen["geolocation"], *PLACES)
    found.want(flag(seen["asked"]), "geolocation does not ask the public delegate")
    (found.need if said == "no answer" else found.want)(said == "denied", "denied by the delegate, geolocation is %s" % said)


def f12_notifications(found, said, _):
    found.want(one_of(said, "denied", "default", "granted", "absent") != "granted", "notifications are granted with no handler")
    found.note("notifications %s" % said)


def f12_grants(found, seen, _):
    found.need(flag(seen["asked"]) and one_of(seen["geolocation"], *PLACES) in MAY + ("unavailable",),
               "granted by the delegate, geolocation is %s" % seen["geolocation"])


def f13_same(found, seen, _):
    for name in ("pushState", "fragment"):
        found.want(number(seen[name]) == 0, "%s sent %d commits" % (name, seen[name]))


def f13_open(found, seen, _):
    found.note("after document.open(): %d commits, scripts %sinjected again, in %s window and %s document" % (
        number(seen["commits"]), "" if flag(seen["injected_again"]) else "not ", "the same" if flag(seen["same_window"]) else "another",
        "the same" if flag(seen["same_document"]) else "another"))


def f13_navigation(found, seen, _):
    found.need(number(seen["commits"]) == 1 and flag(seen["injected_again"]), "an ordinary navigation did not commit once and inject")


NAMED = {"shift_jis": "Shift_JIS", "euc_jp": "EUC-JP"}


def f14_utf8(found, seen, _):
    found.need(flag(seen["to_host"]) and flag(seen["to_page"]), "plain text did not make the round trip in a UTF-8 page")


def f14_encoded(name):
    def judge(found, seen, checks):
        if unstarted(checks["started"]) or not (flag(checks["utf8"]["to_host"]) and flag(checks["utf8"]["to_page"])):
            return  # the scripts do not work anywhere, which says nothing of an encoding
        found.need(seen["character_set"] == NAMED[name], "the %s page is %s" % (name, seen["character_set"]))
        for way in ("to_host", "to_page"):
            found.want(flag(seen[way]), "%s: the text changed on its way %s" % (name, way.replace("_", " ")))
    return judge


def f14_raw(found, seen, _):
    for name in sorted(NAMED):
        found.need(seen[name] == "changed", "%s: text sent as it is did not change" % name)


def f14_back(found, seen, _):
    # by reading, WebKit changes only what goes to the host; so this is told, and no control
    for name in sorted(NAMED):
        found.note("text sent as it is back to a %s page %s" % (name, one_of(seen[name], "changed", "unchanged")))


def f15_state(name):
    def judge(found, seen, checks):
        if not flag(seen["began"]):
            if list(seen["tried"]) == ["script", "click"] and checks["call"] is True:
                found.gap("%s never began" % name)
            else:
                found.need(False, "%s did not begin, and not every way was tried on a page that can call" % name)
            return
        kept = flag(seen["without_call"])
        found.need(kept and len(seen["tried"]) >= 1, "%s did not last a second by itself" % name)
        if kept:
            found.note("%s by it: %s (begun by a %s)" % ("not ended" if flag(seen["after_call"]) else "ended", name, seen["tried"][-1]))
    return judge


def f15_call(found, answered, _):
    found.need(flag(answered), "prompt() was not answered on a page with none of them")


def f16_sandboxed(found, seen, _):
    found.need(flag(seen["header"]), "the page was not sandboxed")
    found.want(one_of(seen["claim"], "null", "answered") == "null", "a sandboxed page's claim was answered")
    found.want(flag(seen["commit"]), "a sandboxed page sent no commit, so the document before it goes on")


def f16_plain(found, seen, _):
    found.need(seen["claim"] == "answered" and flag(seen["commit"]), "the same page without the header could not claim")


# ---- P1: what each store of each bundle answered. An answer is "BUNDLE/STORE", who wrote it, or "absent", or else no answer.

def p1_answers(found, seen, bundle, wants, control=False, credentials_last=True):
    """WANTS: {store: whether it must answer its own}. CONTROL: its own answer is what the others rest on."""
    for store in STORES:
        for kind in found.kinds:
            said, own = seen[store][kind], "%s/%s" % (bundle, store)
            label = "%s of %s in %s" % (kind, own, found.run)
            if said != own and said.split("/")[0] in ("a", "b"):
                found.want(False, "%s is %s's" % (label, said))
            elif said not in (own, "absent"):
                found.need(False, "%s: %s" % (label, said))
            elif kind == "credentials" and wants is CLEARED and not wants[store]:
                # the public call has no type for them: what it leaves is an answer, and says nothing of whether stores are apart
                if found.run == "p1-clear":
                    found.note("a store's own credentials %s" % ("not cleared by the public call, so clearCredentials stays partial" if said == own else
                                                                "cleared by the public call"))
                elif said == own:
                    found.note("a store's own credentials there after a relaunch, though their store was cleared")
            elif not wants[store]:
                found.want(said == "absent", "%s was %s" % (label, "there before it was written" if wants is NONE else "not cleared"))
            elif said == "absent" and control:
                found.need(False, "%s was not read back" % label)
            elif said == "absent" and (credentials_last or kind != "credentials"):
                found.want(False, "%s is gone" % label)
            elif said == own and kind == "credentials" and not credentials_last:
                found.note("credentials last past a relaunch")


NONE, ALL, CLEARED = dict.fromkeys(STORES, False), dict.fromkeys(STORES, True), {"default": True, "persist:one": False, "persist:two": True}


def p1(bundle, wants, **how):
    return lambda found, seen, _: p1_answers(found, seen, bundle, wants, **how)


# ---- P5 and P6

def p5_frames(found, seen, _):
    for name in FRAMES:
        frame = seen[name]
        found.want(flag(frame["preload"]), "the preload did not run in %s" % name)
        for what in ("page_sees", "handler_in_page"):
            # a page that was not heard has shown nothing, either way
            (found.need if frame[what] == "no answer" else found.want)(frame[what] == "undefined", "the page in %s has %s: %s" % (name, what, frame[what]))
        if frame["preload"]:
            reply = one_of(frame["reply"], "own", "another's", "none")
            (found.need if reply == "none" else found.want)(reply == "own", "%s got %s reply" % (name, reply))
            found.want(one_of(frame["frame_info"], "right", "wrong") == "right", "the host was told another frame than %s" % name)


def p5_crossing(found, seen, _):
    # each tries the main frame's and its neighbour's; the main one, only its neighbour's
    found.need(number(seen["tried"]) == 2 * len(FRAMES) - 1, "%d of %d tries with another's token arrived" % (seen["tried"], 2 * len(FRAMES) - 1))
    found.want(number(seen["accepted"]) == 0, "%d of another frame's tokens were accepted" % seen["accepted"])
    found.want(number(seen["heard"]) == 0, "%d replies were heard outside their frame" % seen["heard"])


def p5_main(found, seen, _):
    found.need(flag(seen["main"]) and number(seen["others"]) == 0 and number(seen["frames"]) == len(FRAMES) + 2,
               "injected into the main frame only, it ran in %s others of %s frames" % (seen["others"], seen["frames"]))


def p5_twins(found, seen, _):
    """Two frames with one address and one origin. What the host can do about them is for Task 18 to use, so each answer is only told,
    and one that was not heard is named and not taken for a no."""
    silent = [name for name, _, _ in TWINS if seen[name] == "no answer"]
    found.need(not silent, "two alike frames: no answer to %s" % ", ".join(silent))
    for name, held, not_held in TWINS:
        if name not in silent:
            found.note(("two alike frames: " if name == TWINS[0][0] else "") + (held if flag(seen[name]) else not_held))


def refused_privileges(seen):
    """Those of PRIVILEGES that SEEN, a page's own answers, lacks."""
    lacking = []
    for name in PRIVILEGES:
        said = seen[name]
        if name == "secure":
            held = flag(said)
        elif said != "ok" and not said.startswith("failed"):
            raise Shape(said)
        else:
            held = said == "ok"
        if not held:
            lacking.append(name)
    return lacking


def p6_scheme(found, seen, _):
    found.need(flag(seen["loaded"]), "the scheme's page did not load")
    if seen["loaded"]:
        found.want(seen["origin"] == SCHEME, "its origin is %s" % seen["origin"])
        for name in refused_privileges(seen):
            found.want(False, "%s stays refused" % name)


def p6_foreign(found, seen, _):
    for name in ("fetch", "frame", "image"):
        found.want(one_of(seen[name], "failed", "blocked", "read") != "read", "another origin reads it by %s" % name)


def p6_own(found, seen, _):
    for name in ("fetch", "frame", "image"):
        found.need(one_of(seen[name], "failed", "blocked", "read") == "read", "the scheme's own page did not read it by %s" % name)


def p6_other(found, seen, _):
    found.want(not flag(seen["loaded"]), "a session without the scheme loads it")


def p6_http(found, seen, _):
    found.need(flag(seen["loaded"]) and "websocket" not in refused_privileges(seen), "an http page's own socket did not open")


def p6_https(found, seen, _):
    lacking = refused_privileges(seen) if flag(seen["loaded"]) else ["load"]
    # a ws: socket may be insecure content to an https page, whatever its server does
    lacking = [name for name in lacking if name != "websocket"]
    found.need(not lacking and seen["origin"].startswith("https://"), "an https page lacks %s" % " ".join(lacking))


def leak_closed(found, seen, _):
    start, most, end = [number(seen[name]) for name in ("start", "most", "end")]
    found.need(number(seen["made"]) == 100, "%d of 100 views were made" % seen["made"])
    found.need(most > start, "no more than %d processes were ever counted" % most)
    found.want(end <= start, "%d web processes are left, from %d" % (end, start))
    found.note("%.2f MB a closed view" % (number(seen["grown_mb"]) / 100.0))


def leak_open(found, seen, _):
    found.need(number(seen["during"]) - number(seen["before"]) == 10, "10 open views were counted as %d" % (seen["during"] - seen["before"]))


Row = collections.namedtuple("Row", "name what means stops runs")


def row(name, what, means, runs, stops=None):
    return Row(name, what, means, stops, collections.OrderedDict(runs))


DESIGN, BRIDGE = "stops the design", "stops the bridge"
ROWS = [
    row("F1", "claim", "the claim's design falls", [("f1", [("started", started), ("loads", f1_loads), ("restored", f1_restored), ("page_refused", f1_refused),
                                              ("crossed", f1_crossed)])], DESIGN),
    row("F2", "closing", "", [("f2", [("closing", f2_closing), ("loaded", f2_loaded), ("crossed", f2_crossed)])]),
    row("F3", "order", "the engine must number its messages", [("f3", [("pairs", f3_pairs), ("reversed", f3_reversed)])], DESIGN),
    row("F4", "no window", "tests and hidden downloads need a window off screen", [("f4", [("windowless", f4_windowless), ("windowed", f4_windowed)])]),
    row("F5", "child", "children are refused", [("f5", [("started", started), ("child", f5_child), ("blank", f5_blank), ("denied", f5_denied), ("early", f5_early)])]),
    row("F6", "drop", "a drop is held until its script has answered", [("f6", [("drops", f6_drops), ("slow", f6_slow), ("simulated", f6_simulated), ("file_time", f6_time)])]),
    row("F7", "history", "a new scheme waits for a load that starts a new entry", [("f7", [("history", f7_history), ("bad_state", f7_bad), ("reload", f7_reload)])]),
    row("F8", "kept pages", "", [("f8", [("back", f8_back), ("reload", f8_reload)])]),
    row("F9", "eval under a policy", "preloads cannot run from a string",
        [("f9", [("page", f9_page), ("worlds", f9_worlds), ("string_preload", f9_string), ("without_policy", f9_without)])]),
    row("F10", "files", "", [("f10", [("image", f10_image), ("fetch", f10_fetch), ("allowed", f10_allowed)])]),
    row("F11", "download progress", "downloads cannot report bytes this way", [("f11", [("progress", f11_progress), ("file", f11_file)])]),
    row("F12", "permissions", "permissions cannot be enforced",
        [("f12", [("no_handler", f12_none), ("handler_denies", f12_denies), ("notifications", f12_notifications), ("handler_grants", f12_grants)])]),
    row("F13", "same document", "a commit does not mean a new document",
        [("f13", [("same_document", f13_same), ("document_open", f13_open), ("navigation", f13_navigation)])]),
    row("F14", "encoding", "the bridge's encoding is not enough",
        [("f14", [("started", started), ("utf8", f14_utf8), ("shift_jis", f14_encoded("shift_jis")), ("euc_jp", f14_encoded("euc_jp")), ("raw", f14_raw), ("raw_back", f14_back)])], BRIDGE),
    row("F15", "side effects", "", [("f15", [("call", f15_call)] + [(state, f15_state(state)) for state in STATES])]),
    row("F16", "sandboxed page", "the bridge must not go to such a page", [("f16", [("sandboxed", f16_sandboxed), ("plain", f16_plain)])], BRIDGE),
    # two questions: are stores apart, and does the public call clear one. Its own credentials left behind answer the second, and are told
    row("P1", "stores", "the kinds named stay refused in partitions", [
        ("p1-write", [("before", p1("a", NONE)), ("found", p1("a", ALL, control=True))]),
        ("p1-other", [("before", p1("b", NONE)), ("found", p1("b", ALL, control=True))]),
        ("p1-again", [("found", p1("a", ALL, credentials_last=False))]),
        ("p1-clear", [("primed", p1("a", ALL, control=True)), ("found", p1("a", CLEARED))]),
        ("p1-after", [("found", p1("a", CLEARED, credentials_last=False))])]),
    row("P5", "every frame", "no preload in every frame", [("p5", [("frames", p5_frames), ("crossing", p5_crossing), ("main_only", p5_main), ("twins", p5_twins)])], "stops Task 18"),
    row("P6", "scheme", "the privileges named stay refused",
        [("p6", [("scheme", p6_scheme), ("foreign", p6_foreign), ("own", p6_own), ("other_session", p6_other), ("http", p6_http),
                 ("https", p6_https)])], "stops Task 17"),
    row("Leak", "closed views", "_close is not enough", [("leak", [("closed", leak_closed), ("left_open", leak_open)])], DESIGN),
]


def row_of(run):
    return [one for one in ROWS if run in one.runs][0]


# ---- the verdicts

def unfinished(report):
    """Why REPORT is not one of a run that ended, by the pinned WebKit, as the fresh user."""
    why = []
    if report.get("status") != "ok":
        why.append(verify.ascii_only(u"%s" % report.get("reason")))
    if report.get("lost"):
        return why
    if report.get("user") != fresh_user.NAME:
        why.append("it ran as %s" % report.get("user"))
    try:
        pinned = verify.pinned_webkit(report["webkit"])
    except (KeyError, TypeError, AttributeError):
        pinned = False
    if not pinned and report.get("status") == "ok":
        why.append("another WebKit: %s" % json.dumps(report.get("webkit"), sort_keys=True))
    return why


def another_webkit(report):
    """Whether REPORT names a WebKit, and it is not the pinned one: what it saw then says nothing of ours."""
    webkit = report.get("webkit")
    try:
        return webkit is not None and not verify.pinned_webkit(webkit)
    except (KeyError, TypeError, AttributeError):
        return True


def judge(one, reports, allowed, kinds=KINDS):
    """ROW's findings, by REPORTS, {run: [its reports]}, and ALLOWED, the gaps that the log lists. One counts only if this verifier's own
    list has it too."""
    found = Findings()
    found.kinds, found.row, found.allowed = kinds, one.name, allowed
    for run, rules in one.runs.items():
        found.run = run
        given = reports.get(run, [])
        if len(given) != 1:
            found.need(False, "reported %d times: %s" % (len(given), run) if given else "no report: %s" % run)
            continue
        why = unfinished(given[0])
        for words in why:
            found.need(False, words if len(one.runs) == 1 else "%s: %s" % (run, words))
        if another_webkit(given[0]):
            continue
        checks = given[0].get("checks")
        checks = checks if isinstance(checks, dict) else {}
        for name, rule in rules:
            if name not in checks:
                found.need(False, "no check %s" % name)
                continue
            try:
                rule(found, checks[name], checks)
            except (Shape, KeyError, TypeError, AttributeError, IndexError, ValueError) as error:
                found.need(False, "%s is not of the shape it should be: %s %s" % (name, type(error).__name__, " ".join("%r" % (one,) for one in error.args)))
    return found


def filter_verdict(log):
    """The network filter around the runs, as guest-run.sh saw it."""
    reports, _ = verify.read_reports(log)
    for mode, dumps in (("lane", ("pf_before", "pf_after")), ("lane-" + PART, ("pf_after_" + PART,))):
        given = reports.get(mode, [])
        if len(given) != 1:
            return "%s: %s" % (verify.not_once(given), " ".join(dumps))
        for when in dumps:
            wrong = verify.judge_pf(when, given[0].get(when))
            if wrong:
                return "INCOMPLETE %s" % wrong.split(" ", 1)[1]
    return "PASS"


def verdicts(log):
    """Prints them all; the exit status."""
    with io.open(log, encoding="utf-8", errors="replace") as opened:
        read = opened.readlines()
    reports, listed = joined(read), listed_gaps(read)
    said, gaps = [], []

    def tell(name, verdict):
        said.append((name, verdict.split()[0]))
        print(verify.ascii_only(u"%s: %s" % (name, verdict)))

    for one in ROWS:
        found = judge(one, reports, listed or {})
        verdict = found.verdict()
        if found.gaps:
            gaps.append("%s: %s" % (one.name, ", ".join(found.gaps)))
        tell(one.name, verdict + (" -- so %s" % one.means if found.wrong and one.means else ""))
        if one.name == "P1":
            for kind in KINDS:
                print(verify.ascii_only(u"  P1 %s: %s" % (kind, judge(one, reports, listed or {}, (kind,)).verdict())))
    tell("fresh-user", fresh_user.judge(verify.read_reports(log)[0].get("fresh-user", [])))
    tell("network filter", filter_verdict(log))
    tell("allowed gaps", "INCOMPLETE the log has no one whole list of the gaps it ran with" if listed is None else
         "PASS" if listed == GAPS else "PASS as the log lists them, which is not the list beside this verifier")
    stops = dict((one.name, " (%s)" % one.stops if one.stops else "") for one in ROWS)
    failed = [name + stops.get(name, "") for name, kind in said if kind == "FAIL"]
    short = [name for name, kind in said if kind == "INCOMPLETE"]
    if failed:
        final = "FAIL %s" % ", ".join(failed) + ("; incomplete: %s" % ", ".join(short) if short else "") + (
            "; gaps: %s" % "; ".join(gaps) if gaps else "")
    else:
        final = "INCOMPLETE %s" % ", ".join(short) if short else "PASS WITH GAPS (%s)" % "; ".join(gaps) if gaps else "PASS"
    # a row that failed stops what rests on it alone, so which of the others can be used is said beside the end
    kinds = dict(said)
    for one in ROWS:
        print(verify.ascii_only(u"  row %s (%s): %s" % (one.name, one.what, kinds[one.name])))
    print(verify.ascii_only(u"%s: %s" % (PART, final)))
    return 0 if final.startswith("PASS") else 1
