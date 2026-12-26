#!/usr/bin/env python3
# platform: host-agnostic -- python 2.7, which is all native 10.9 has, and python3
# spec: electron/tests/trace/trace.m -- compares the traces it writes; one that recorded too little is INCOMPLETE,
#       never PASS (electron/tests/trace/test_trace_compare.py)
"""usage: trace_compare.py lanes DIR...
       trace_compare.py compare --varying FILE --before DIR... --after DIR...

Each DIR holds one pass's fd3.out, fd3.in and bridge.jsonl. A lane is a stream (fd3.out and bridge.in go to the app's
side, fd3.in and bridge.out to the page's), a frame's type, its method, event or channel, and its view; a reply is in
its request's lane, prefixed "res" or "reply".
lanes prints the lanes that are not the same in every DIR, one a line, then a "#" line with how many they are and the
share of all frames they hold, and exits 0. compare prints the same share for the lanes FILE lists.
compare prints "FAIL lane ..." for each lane that differs, "INCOMPLETE ..." for each reason a trace cannot be judged,
or "PASS"; it exits 0 on PASS, 1 on FAIL, 2 on INCOMPLETE, which wins over FAIL. A lane that is the same in every
--before pass must be the same in every --after pass, listed or not. One that varies must be named in FILE (one a
line, "#" starts a comment), and is then compared by the set of frames seen, whatever ids they carry: an --after pass
may hold no frame that no --before pass held, and must hold every frame that all of them did. Heartbeats are not
compared, except that a stream which had any must still have one.
"""
import argparse
import collections
import json
import os
import re
import sys

STREAMS = ("fd3.in", "fd3.out", "bridge.jsonl")
TEXT = type(u"")
INTEGERS = (int, type(1 << 80))
HEARTBEAT = "__electron_heartbeat"
# spec: electron/runtime/host/EHChannel.m -- the frame types each side writes, and the key that names each
FD3_NAMES = {"fd3.in": {"cmd": "m", "res": None}, "fd3.out": {"evt": "n", "call": "m", "res": None}}
BRIDGE_KINDS = {"send": "in", "sendSync": "in", "log": "in", "preloadFailed": "in", "reply": "out", "script": "out"}
DISPATCH = "window.__electronRuntime.dispatch("
NOTE_PATHS = "window.__electronNoteFilePaths("


class Incomplete(Exception):
    """A trace that recorded too little to be judged."""


def pairs(items):
    """A JSON object; one that names a key twice never equals one that names it once."""
    made = dict(items)
    if len(made) != len(items):
        made[u"\x01repeated"] = [[key, value] for key, value in items]
    return made


def decode(text):
    return json.loads(text, object_pairs_hook=pairs)


def check_frame(stream, frame):
    if not isinstance(frame, dict):
        return "is no object"
    if stream == "bridge.jsonl":
        kind = frame.get("kind")
        if not isinstance(kind, TEXT) or BRIDGE_KINDS.get(kind) != frame.get("dir"):
            return "has no known kind and direction"
        if "text" not in frame or not isinstance(frame.get("view"), INTEGERS):
            return "has no text or no view"
        return None
    kind = frame.get("t")
    if not isinstance(kind, TEXT) or kind not in FD3_NAMES[stream]:
        return "has no frame type %s carries" % stream
    name = FD3_NAMES[stream][kind]
    if name and not isinstance(frame.get(name), TEXT):
        return "names nothing"
    if kind in ("res", "call") and "id" not in frame:
        return "has no id"
    return None


def read_stream(directory, stream):
    path = os.path.join(directory, stream)
    if not os.path.isfile(path):
        raise Incomplete("no %s" % stream)
    with open(path, "rb") as opened:
        data = opened.read()
    if not data:
        raise Incomplete("%s is empty" % stream)
    if not data.endswith(b"\n"):
        raise Incomplete("%s ends inside a frame" % stream)
    frames = []
    for number, line in enumerate(data[:-1].split(b"\n"), 1):
        try:
            frame = decode(line.decode("utf-8"))
        except ValueError:
            raise Incomplete("%s line %d is not JSON" % (stream, number))
        wrong = check_frame(stream, frame)
        if wrong:
            raise Incomplete("%s line %d %s" % (stream, number, wrong))
        frames.append(frame)
    return frames


def script_parts(text):
    """A script the host composes around JSON, as [before, value, after], so that the JSON's key order is not
    compared; None for any other."""
    for call in (DISPATCH, NOTE_PATHS):
        start = text.find(call)
        if start < 0:
            continue
        start += len(call)
        try:
            value, end = json.JSONDecoder(object_pairs_hook=pairs).raw_decode(text, start)
        except ValueError:
            return None
        if text[end:end + 1] == ")":
            # platform: JavaScript before ES2019 ends a line at a raw U+2028 or U+2029, even in a string
            return [text[:start], value, text[end:], bool(re.search(u"[\u2028\u2029]", text[start:end]))]
    return None


def page_value(record):
    """(how a bridge record's text reads, what it says): "absent" is no string, "json" and "parts" are decoded, and
    "raw" is any other text, so that no two of them compare equal."""
    text, kind = record["text"], record["kind"]
    if not isinstance(text, TEXT):
        return "absent", text
    if kind == "script":
        parts = script_parts(text)
        return ("parts", parts) if parts else ("raw", text)
    if kind in ("send", "sendSync", "reply"):
        try:
            return "json", decode(text)
        except ValueError:
            pass
    return "raw", text


def channel_of(value):
    channel = value.get("channel") if isinstance(value, dict) else None
    return channel if isinstance(channel, TEXT) else None


def check_whole(streams):
    """Refuses a trace whose streams show that a hook recorded less than went by."""
    bridge = [(record,) + page_value(record) for record in streams["bridge.jsonl"]]
    if [record.get("seq") for record, _, _ in bridge] != list(range(1, len(bridge) + 1)):
        raise Incomplete("bridge.jsonl's seq does not count up from 1")
    for way in ("in", "out"):
        if not [1 for record, _, value in bridge if record["dir"] == way and channel_of(value) != HEARTBEAT]:
            raise Incomplete("bridge.jsonl records nothing going %s" % way)

    def bridged(kind):
        return len([1 for record, _, _ in bridge if record["kind"] == kind])

    # spec: electron/runtime/host/EHWindow.m EHBridge -- it forwards each message a page sends at most once
    for kind, name, frame_type in (("send", "ipc.rendererAsync", "evt"), ("sendSync", "ipc.rendererSync", "call")):
        forwarded = len([1 for frame in streams["fd3.out"] if frame["t"] == frame_type
                         and frame[FD3_NAMES["fd3.out"][frame_type]] == name])
        if forwarded > bridged(kind):
            raise Incomplete("fd3.out has %d %s and bridge.jsonl %d %s: the bridge hook missed some"
                             % (forwarded, name, bridged(kind), kind))
    # spec: electron/runtime/host/EHApp.m window.executeJavaScript -- a reply that is not null came from a script run
    asked = set(json.dumps(frame["id"]) for frame in streams["fd3.in"]
                if frame["t"] == "cmd" and frame["m"] == "window.executeJavaScript" and "id" in frame)
    answered = len([1 for frame in streams["fd3.out"] if frame["t"] == "res" and frame.get("r") is not None
                    and json.dumps(frame["id"]) in asked])
    ran = len([1 for record, reads, _ in bridge if record["kind"] == "script" and reads != "parts"])
    if answered > ran:
        raise Incomplete("%d window.executeJavaScript were answered and bridge.jsonl has %d such scripts: the script "
                         "hook missed some" % (answered, ran))


def read_frames(directory):
    """{stream: [frame]} for one pass, or Incomplete."""
    for name in ("error.txt", "crash.txt"):
        path = os.path.join(directory, name)
        if os.path.exists(path):
            with open(path, "rb") as opened:
                first = re.sub(r"[^ -~]", "?", opened.readline().decode("latin-1").strip())
            raise Incomplete("%s: %s" % (name, first))
    streams = dict((stream, read_stream(directory, stream)) for stream in STREAMS)
    check_whole(streams)
    return streams


class Names(object):
    """Numbers values by first use, each apart from every other."""

    def __init__(self):
        self.seen = {}
        self.count = collections.defaultdict(int)

    def of(self, space, value, counter=None):
        key = (space, json.dumps(value, sort_keys=True))
        if key not in self.seen:
            counter = space if counter is None else counter
            self.count[counter] += 1
            self.seen[key] = (counter, self.count[counter])
        return self.seen[key]


# spec: compare's "whatever ids they carry" -- what is numbered by first use is marked, so that loosely() can drop it
def mark(kind, name):
    return u"\x01%s:%s\x02" % (kind, name)


def loosely(rendered):
    return re.sub(r"\\u0001([a-z]+):.*?\\u0002", r"<\1>", rendered)


PORT = re.compile(r"(?<=127\.0\.0\.1:)\d{1,5}(?!\d)|(?<=localhost:)\d{1,5}(?!\d)")
# platform: Darwin's per-user directories are /var/folders/XX/YYYY/T and C, and /private/var is /var
USER_DIR = re.compile(r"(?<=/var/folders/)[^/\s\"']+/[^/\s\"']+(?=/[TC0](?:/|$))")
# spec: electron/tests/baseline/guest-baseline.sh, electron/upstream/tests/app/main.js -- the two mktemp names
MADE_DIR = re.compile(r"(?<=/)(guest-[a-z-]+\.|api-test-)[A-Za-z0-9]{6}(?:/run\d+)?(?=/|$)")
MILLISECONDS = re.compile(r"(?<![\d.])1[4-9]\d{11}(?:\.\d+)?(?!\d)")
HTTP_DATE = re.compile(r"(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), \d\d [A-Z][a-z][a-z] 20\d\d \d\d:\d\d:\d\d GMT")
# spec: electron/upstream/tests/app/suites/02-clipboard.js -- it writes "api-test-" and its PID
PID_MARK = re.compile(r"(?<=(?<![/\w])api-test-)[1-9]\d*(?!\w)")
PID_KEYS = ("pid", "processId", "osProcessId")
# spec: electron/runtime/host/EHApp.m desktop.getSources -- a window server number inside an id
WINDOW_NUMBER = re.compile(r"(?<=^window:)\d+(?=:\d+$)")


class Masks(object):
    """Replaces what differs between any two runs. A port, a PID, a made directory and a window server number are each
    named by the lane and place they were first used in, and keep that name in every lane."""

    def __init__(self):
        self.names = Names()

    # A lane that comes and goes can take the first use of a value from a stable lane that shares it, and so make the
    # stable one vary too. If the share of frames in varying lanes is high in the first guest run that traces, number
    # values by how many lanes use them instead; that run's raw traces must be saved, so that it takes no other run
    def name(self, kind, value, lane):
        return mark(kind, u"%s#%d" % self.names.of(kind, value, lane))

    def text(self, text, lane):
        for kind, pattern in (("port", PORT), ("window", WINDOW_NUMBER), ("pid", PID_MARK)):
            text = pattern.sub(lambda match: self.name(kind, int(match.group(0)), lane), text)
        text = MADE_DIR.sub(lambda match: match.group(1) + self.name("dir", match.group(0), lane), text)
        return HTTP_DATE.sub(u"<date>", MILLISECONDS.sub(u"<ms>", USER_DIR.sub(u"<user>", text)))

    def value(self, value, lane, key=None):
        if isinstance(value, TEXT):
            return self.text(value, lane)
        if isinstance(value, dict):
            # numbered in key order, which is not the order the keys were written in
            items = [[self.text(name, lane), self.value(value[name], lane, name)] for name in sorted(value)]
            return dict(items) if len(dict(items)) == len(items) else {u"\x01alike": items}
        if isinstance(value, list):
            return [self.value(inner, lane) for inner in value]
        if isinstance(value, bool) or value is None:
            return value
        if key in PID_KEYS and isinstance(value, INTEGERS) and value > 0:
            return self.name("pid", value, lane)
        if 1.4e12 <= value < 2e12:
            return u"<ms>" if isinstance(value, INTEGERS) else u"<ms float>"
        return value


def lane_name(*parts):
    return u" ".join(json.dumps(part)[1:-1] for part in parts if part)


def normalize(streams):
    """[(lane, frame, frame without its numbered names)], each stream's heartbeats as one frame. Two frames are the same when their text
    is: JSON with sorted keys, where 1, 1.0 and true all differ, as Python's == does not say."""
    opaque, bridges = Names(), Names()
    found, beating = [], set()

    # spec: electron/runtime/js/electron/browser-window.js nextWindowId -- Node counts windows up from 1, so the same
    #       window has the same id in every pass, and another id is a difference
    def window(value):
        return u"w%s" % json.dumps(value)

    def named(part, family, lane):
        """PART with the ids at its top level named by where they were first used, which other lanes then share."""
        if not isinstance(part, dict):
            return part
        part = dict(part)
        for key in ("requestId", "downloadId"):
            if part.get(key) is not None:
                part[key] = mark("id", u"%s#%d" % opaque.of((key, family), part[key], lane))
        return part

    def add(lane, value):
        found.append((lane, value))

    def beat(stream):
        """How many heartbeats go by is up to the clock; that there are any is not."""
        if stream not in beating:
            beating.add(stream)
            add(lane_name(stream, u"heartbeat"), u"some")

    def subject(frame):
        part = frame.get("p")
        if not isinstance(part, dict):
            return (frame.get("m") or frame.get("n"),)
        seen = window(part["windowId"]) if part.get("windowId") is not None else None
        return (frame.get("m") or frame.get("n"), channel_of(part), seen)

    numbers = Names()
    requests = {}
    for stream, reply_stream in (("fd3.in", "fd3.out"), ("fd3.out", "fd3.in")):
        for frame in streams[stream]:
            if frame["t"] in ("cmd", "call") and "id" in frame:
                about = subject(frame)
                number = numbers.of((stream, about), frame["id"])[1]
                requests[(reply_stream, json.dumps(frame["id"]))] = (about, number)

    # spec: electron/runtime/host/EHWindow.m describeRequest:, EHProtocol.m -- the host makes these ids, so fd3.out is
    #       where they are first used
    for stream in ("fd3.out", "fd3.in"):
        for frame in streams[stream]:
            if channel_of(frame.get("p")) == HEARTBEAT:
                beat(stream)
                continue
            about, number = subject(frame), None
            if frame["t"] == "res":
                about, number = requests.get((stream, json.dumps(frame["id"])), ((u"?",), None))
            elif "id" in frame:
                number = numbers.of((stream, about), frame["id"])[1]
            lane = lane_name(stream, frame["t"], *about)
            family = ((about[0] or "").split(".")[0], about[2] if about[0].startswith("ipc.") else None)
            frame = dict(frame)
            if "id" in frame:
                frame["id"] = mark("id", number if number else u"?%s" % json.dumps(frame["id"]))
            for key in ("p", "r"):
                if key in frame:
                    frame[key] = named(frame[key], family, lane)
            add(lane, frame)

    waiting = collections.defaultdict(list)
    for record in streams["bridge.jsonl"]:
        (reads, value), kind = page_value(record), record["kind"]
        channel = channel_of(value)
        if channel == HEARTBEAT:
            beat("bridge.jsonl")
            continue
        # spec: electron/tests/trace/trace.m numberOf -- it numbers bridges and web views apart
        view = u"view%d" % bridges.of("page" if kind == "script" else "bridge", record["view"])[1]
        if kind == "script":
            channel = u"evaluate"
            if reads == "parts":
                channel = channel_of(value[1]) or u"paths"
                value[1] = named(value[1], ("bridge", view), u"bridge.out")
            elif value and "window.__electronRuntime = {" in value:
                channel = u"preload"
        else:
            if kind == "sendSync":
                waiting[view].append(channel or u"?")
            elif kind == "reply":
                channel = waiting[view].pop() if waiting[view] else u"?"
            value = named(value, ("bridge", view), u"bridge.in")
        rest = dict((key, record[key]) for key in record if key not in ("seq", "dir", "kind", "view", "text"))
        add(lane_name(u"bridge." + record["dir"], kind, channel, view), dict(rest, text=[reads, value]))

    # masked lane by lane, so that which lane went first, which is not compared, numbers nothing
    masks, made = Masks(), [None] * len(found)
    for number in sorted(range(len(found)), key=lambda number: found[number][0]):
        lane, value = found[number]
        rendered = json.dumps(masks.value(value, lane), sort_keys=True)
        made[number] = (lane, rendered, loosely(rendered))
    return made


def lanes(normalized):
    """{lane: [(frame, frame without its numbered names)]}, in the order each lane was first used."""
    found = collections.OrderedDict()
    for lane, exact, loose in normalized:
        found.setdefault(lane, []).append((exact, loose))
    return found


def varying_lanes(passes):
    """The lanes that are not the same in every one of PASSES."""
    return [lane for lane in every_lane(passes) if len(set(json.dumps(one.get(lane, [])) for one in passes)) > 1]


def every_lane(passes):
    return list(collections.OrderedDict((lane, 1) for one in passes for lane in one))


def share(passes, some):
    """The frames SOME lanes hold in PASSES, of all there are."""
    held = sum(len(frames) for one in passes for lane, frames in one.items() if lane in some)
    every = sum(len(frames) for one in passes for frames in one.values())
    return "%d of %d frames (%.1f%%)" % (held, every, 100.0 * held / every)


def shorten(rendered):
    return rendered if len(rendered) <= 300 else rendered[:300] + "..."


def difference(want, got):
    """Why GOT, a lane's frames in order, is not WANT."""
    for number, (a, b) in enumerate(zip(want, got), 1):
        if a[0] != b[0]:
            at = next((i for i, (x, y) in enumerate(zip(a[0], b[0])) if x != y), min(len(a[0]), len(b[0])))
            start = max(0, at - 100)
            return "frame %d was %s and is %s" % (number, shorten(a[0][start:]), shorten(b[0][start:]))
    longer = want if len(want) > len(got) else got
    return "has %d frame(s), not %d; the first unmatched is %s" % (
        len(got), len(want), shorten(longer[min(len(want), len(got))][0]))


def compare(before, after, varying):
    """The reasons AFTER is not BEFORE, each a list of lanes() results, as "lane ..." lines; none when it is."""
    wrong = []
    unstable = set(varying_lanes(before))
    for lane in every_lane(before + after):
        if lane in unstable and lane not in varying:
            wrong.append("lane %s varies before the change and is not listed" % lane)
            continue
        for number, one in enumerate(after, 1):
            got = one.get(lane, [])
            if lane not in unstable:
                want = before[0].get(lane, [])
                if [exact for exact, _ in want] != [exact for exact, _ in got]:
                    wrong.append("lane %s: after pass %d: %s" % (lane, number, difference(want, got)))
                continue
            held = [set(loose for _, loose in earlier.get(lane, [])) for earlier in before]
            frames = set(loose for _, loose in got)
            for text, odd in (("a frame no earlier pass held", frames - set.union(*held)),
                              ("no frame every earlier pass held", set.intersection(*held) - frames)):
                if odd:
                    wrong.append("lane %s: after pass %d: %s: %s" % (lane, number, text, shorten(min(odd))))
    return wrong


def read_passes(directories):
    """([lanes() of each], [why each other could not be read])."""
    read, wrong = [], []
    for directory in directories:
        try:
            read.append(lanes(normalize(read_frames(directory))))
        except Incomplete as reason:
            wrong.append("%s: %s" % (directory, reason))
        except EnvironmentError as reason:
            wrong.append("%s: %s" % (directory, reason))
    return read, wrong


def say(verdict, reasons):
    for reason in reasons:
        print("%s %s" % (verdict, reason))


def main(arguments):
    parser = argparse.ArgumentParser(usage=__doc__[len("usage: "):])
    commands = parser.add_subparsers(dest="command")
    one = commands.add_parser("lanes")
    one.add_argument("passes", nargs="+")
    two = commands.add_parser("compare")
    two.add_argument("--varying", required=True)
    two.add_argument("--before", nargs="+", required=True)
    two.add_argument("--after", nargs="+", required=True)
    asked = parser.parse_args(arguments)
    if asked.command is None:
        parser.error("lanes or compare")

    if asked.command == "lanes":
        if len(asked.passes) < 2:
            say("INCOMPLETE", ["one pass cannot show what varies"])
            return 2
        passes, wrong = read_passes(asked.passes)
        say("INCOMPLETE", wrong)
        if wrong:
            return 2
        found = varying_lanes(passes)
        for lane in found:
            print(lane)
        # a comment, so that this output can become the list compare reads
        print("# %d of %d lanes %s, holding %s" % (len(found), len(every_lane(passes)),
                                                   "varies" if len(found) == 1 else "vary", share(passes, found)))
        return 0

    directories = asked.before + asked.after
    if len(set(os.path.realpath(directory) for directory in directories)) != len(directories):
        say("INCOMPLETE", ["one pass is named twice"])
        return 2
    try:
        with open(asked.varying) as listing:
            varying = set(line.strip() for line in listing if line.strip() and not line.startswith("#"))
    except EnvironmentError as reason:
        say("INCOMPLETE", [str(reason)])
        return 2
    before, wrong = read_passes(asked.before)
    after, more = read_passes(asked.after)
    if wrong or more:
        say("INCOMPLETE", wrong + more)
        return 2
    print("compared %d lanes, %d frames in the first pass; %d lanes vary" % (
        len(every_lane(before + after)), sum(len(frames) for frames in before[0].values()),
        len(varying_lanes(before))))
    print("%d lanes are listed as varying, %d of them in no pass; the others hold %s" % (
        len(varying), len(varying - set(every_lane(before + after))), share(before + after, varying)))
    differences = compare(before, after, varying)
    say("FAIL", differences)
    if differences:
        return 1
    print("PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
