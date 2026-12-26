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
or "PASS"; it exits 0 on PASS, 1 on FAIL, 2 on INCOMPLETE, which wins over FAIL. Before that it prints "history ..."
lines, which change no verdict: a person must see whether a page that goBack or goForward replaced shows in as many
passes after the change as before (see overtaken_loads). A lane that is the same in every --before pass must be the same
in every --after pass, listed or not. One that varies must be named in FILE (one a
line, "#" starts a comment), and is then compared by the set of frames seen, whatever ids they carry: an --after pass
may hold no frame that no --before pass held, and must hold every frame that all of them did. Heartbeats are not
compared, except that a stream which had any must still have one.
What the clock, the kernel, WebKit or Quartz makes differ between two passes of one host is masked by lane and field;
the comments below "What follows" say what and why.
"""
import argparse
import base64
import collections
import hashlib
import json
import os
import re
import struct
import sys
import zlib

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
    # stable one vary too. No lane of guest run G1 did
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


# What follows is what differed among the five traced passes of the unmodified host in guest run G1 (51867871824), each
# taken out as narrowly as its cause allows. A value that has not the shape its cause gives it is left as it is, and so
# differs.

SYNC, FINDINGS = u"api-test-sync", u"api-test-findings"
# spec: electron/upstream/tests/app/preload.js -- what the suites' preload sends on every page load; SYNC goes first,
#       so it is where a load starts in fd3.out, which has no frame for the preload itself
PRELOAD_SENDS = (SYNC, u"api-test-invoke", u"api-test-invoke-throws", FINDINGS)
INVOKE_REPLY = u"__electron_invoke_reply"


# spec: reload_note -- the window and the views are the suites' first
RELOAD_LANES = frozenset(
    [u"fd3.out evt window.didNavigate w1", u"fd3.out loads and IPC in order w1", u"fd3.out call ipc.rendererSync %s w1" % SYNC,
     u"fd3.in res ipc.rendererSync %s w1" % SYNC, u"fd3.in cmd window.send %s w1" % INVOKE_REPLY,
     u"bridge.out script preload view1", u"bridge.in sendSync %s view1" % SYNC, u"bridge.out reply %s view1" % SYNC,
     u"bridge.out script %s view1" % INVOKE_REPLY] +
    [u"fd3.out evt ipc.rendererAsync %s w1" % channel for channel in PRELOAD_SENDS[1:]] +
    [u"bridge.in send %s view1" % channel for channel in PRELOAD_SENDS[1:]])
LOAD_EVENTS = ("window.willNavigate", "window.didStartLoading", "window.didNavigate", "window.didNavigateInPage",
               "window.didFinishLoad", "window.didFailLoad")


def payload(frame):
    return frame["p"] if isinstance(frame.get("p"), dict) else {}


def unbase64(text):
    if not isinstance(text, TEXT) or not re.match(r"(?:[A-Za-z0-9+/]{4})+(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$|"
                                                  r"(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)$", text):
        return None
    return base64.b64decode(text.encode("ascii"))


def idle_seconds(value):
    """How long the guest has been idle is up to the clock; that it is some seconds, and less than a day, is not."""
    if isinstance(value, INTEGERS) and not isinstance(value, bool) and 0 < value < 86400:
        return u"<idle seconds>"
    return value


# platform: Quartz PDFContext -- a font subset's tag, the document's ID and its dates are new in every PDF. The tag is
#           in the packed font too, whose packed length moves every offset after it
PDF_TAG = re.compile(br"(?<![A-Z])[A-Z]{6}(?=\+[A-Za-z])")
PDF_DATE = re.compile(br"\(D:20\d{12}Z00'00'\)")
PDF_ID = re.compile(br"/ID \[ <([0-9a-f]{32})>\s<\1> \]")
PDF_STREAM = re.compile(br"/Length (\d+) 0 R(?P<rest>[^>]*>>\s+stream\r?\n)(?P<packed>.*?)\r?\nendstream", re.S)


def font_parts(font):
    """FONT without what is between its table directory and its first table, which Quartz leaves as it finds it: up to
    16 bytes of its own memory."""
    if font[:4] != b"true" or len(font) < 12:
        return font
    end = 12 + 16 * struct.unpack(">H", font[4:6])[0]
    first = min([struct.unpack(">L", font[at + 8:at + 12])[0] for at in range(12, end, 16)] or [0]) \
        if end <= len(font) else 0
    return font[:end] + b"<gap>" + font[first:] if end < first <= end + 16 else font


def pdf_parts(text):
    """The PDF in TEXT without what Quartz makes up, once its lengths and offsets are seen to be right."""
    data = unbase64(text)
    if data is None:
        return text
    body, found, tail = data.rpartition(b"\nxref\n")
    table = re.match(br"0 (\d+)\n0000000000 65535 f \n((?:\d{10} 00000 n \n)*)"
                     br"(trailer\n.*\nstartxref\n)(\d+)(\n%%EOF\n?)$", tail, re.S)
    if not found or not table or int(table.group(4)) != len(body) + 1:
        return text
    places = [int(place) for place in re.findall(br"(\d{10}) 00000 n ", table.group(2))]
    if len(places) + 1 != int(table.group(1)) or not all(
            re.match(b"%d 0 obj\\b" % number, data[place:place + 20]) for number, place in enumerate(places, 1)):
        return text
    streams, tags = [], []

    def untagged(some):
        def name(match):
            if match.group(0) not in tags:
                tags.append(match.group(0))
            return b"<tag %d>" % (tags.index(match.group(0)) + 1)
        return PDF_TAG.sub(name, some)

    outline = PDF_STREAM.sub(lambda match: b"/Length <right>" + match.group("rest") + b"endstream", body)
    outline = untagged(outline)
    for match in PDF_STREAM.finditer(body):
        length = b"\n%s 0 obj\n%d\nendobj" % (match.group(1), len(match.group("packed")))
        if body.count(length) != 1:
            return text
        outline = outline.replace(length, b"\n%s 0 obj\n<right>\nendobj" % match.group(1))
        try:
            unpacked = zlib.decompress(match.group("packed"))
        except zlib.error:
            return text
        streams.append([len(unpacked), hashlib.sha1(untagged(font_parts(unpacked))).hexdigest()])
    outline += b"\n" + table.group(3)
    return {u"pdf": PDF_ID.sub(b"/ID <made up>", PDF_DATE.sub(b"(<date>)", outline)).decode("latin-1"),
            u"streams": streams}


def png_rows(data):
    """([width, height, colour type], [[name, digest] of each chunk without pixels], bytes a pixel, rows), or None."""
    if data is None or data[:8] != b"\x89PNG\r\n\x1a\n":
        return None
    at, packed, others, shape = 8, [], [], None
    while at + 12 <= len(data):
        length, name = struct.unpack(">I4s", data[at:at + 8])
        chunk = data[at + 8:at + 8 + length]
        if name == b"IDAT":
            packed.append(chunk)
        else:
            others.append([name.decode("latin-1"), hashlib.sha1(chunk).hexdigest()])
        if name == b"IHDR" and length == 13:
            shape = struct.unpack(">IIBBBBB", chunk)
        at += 12 + length
    if not shape or shape[2] != 8 or shape[3] not in (2, 6) or shape[4:] != (0, 0, 0) or others[-1][0] != u"IEND":
        return None
    width, height, size = shape[0], shape[1], 3 if shape[3] == 2 else 4
    try:
        flat = bytearray(zlib.decompress(b"".join(packed)))
    except zlib.error:
        return None
    line = width * size
    if len(flat) != height * (line + 1):
        return None
    rows, above = [], bytearray(line)
    for start in range(0, len(flat), line + 1):
        kind, row = flat[start], flat[start + 1:start + 1 + line]
        if kind == 1:
            for x in range(size, line):
                row[x] = (row[x] + row[x - size]) & 255
        elif kind == 2:
            row = bytearray([(a + b) & 255 for a, b in zip(row, above)])
        elif kind == 3:
            for x in range(line):
                row[x] = (row[x] + ((row[x - size] if x >= size else 0) + above[x]) // 2) & 255
        elif kind == 4:
            for x in range(line):
                left, corner = (row[x - size], above[x - size]) if x >= size else (0, 0)
                over = above[x]
                to_left, to_over = abs(over - corner), abs(left - corner)
                to_corner = abs(left + over - corner - corner)
                near = left if to_left <= to_over and to_left <= to_corner else over if to_over <= to_corner else corner
                row[x] = (row[x] + near) & 255
        elif kind != 0:
            return None
        rows.append(row)
        above = row
    return [width, height, shape[3]], others, size, rows


def screen_picture(text):
    """A picture of the whole screen without the menu bar's right half, which has the clock, and the end of the Dock,
    which has the Downloads stack and the Trash: all else on the screen was the same, pixel for pixel, in every pass of
    G1."""
    read = png_rows(unbase64(text))
    if read is None:
        return text
    shape, others, size, rows = read
    width, height = shape[:2]
    digest = hashlib.sha1()
    # the guest's screen is 1280 by 800: the menu bar is 22 rows, and the stack and the Trash differed at 1028 to 1147
    # across, from 732 down. Making a thumbnail spreads each by up to two of its own pixels
    menu_bar, dock = (height * 3 + 99) // 100 + 2, height * 91 // 100 - 2
    left, right = max(width * 8 // 10 - 2, 0) * size, (width * 9 // 10 + 2) * size
    for y, row in enumerate(rows):
        if y < menu_bar:
            row = row[:width // 2 * size]
        elif y >= dock:
            row = row[:left] + row[right:]
        digest.update(bytes(row))
    return {u"screen": shape, u"chunks": others, u"pixels": digest.hexdigest()}


# spec: electron/upstream/tests/app/suites/14-downloads.js -- it leaves the download it cancels in ~/Downloads, so each
#       pass finds one more there, and the host numbers on from it
SLOW_DOWNLOAD = re.compile(r"(?:^|(?<=/))api-test-slow(?:-([1-9]\d*))?\.bin$")


class Settled(object):
    """Takes out of single frames of fd3 what G1 saw differ."""

    def __init__(self):
        self.ciphers = Names()
        self.first_slow = None
        self.requests = {}
        self.latest = None

    def cipher(self, value):
        data = unbase64(value)
        # platform: AES in CBC -- a new IV each time, and whole blocks
        if not data or len(data) % 16:
            return value
        return u"%s of %d bytes" % (mark("cipher", u"%d" % self.ciphers.of("cipher", value)[1]), len(data))

    def result(self, method, value):
        if method == "power.getSystemIdleTime":
            return idle_seconds(value)
        if method == "safeStorage.encrypt":
            return self.cipher(value)
        if method == "window.printToPDF" and isinstance(value, dict) and "pdf" in value:
            return dict(value, pdf=pdf_parts(value["pdf"]))
        if method == "desktop.capture" and isinstance(value, dict) and "png" in value:
            return dict(value, png=screen_picture(value["png"]))
        if method == "desktop.getSources" and isinstance(value, dict) and isinstance(value.get("sources"), list):
            return dict(value, sources=[
                dict(source, thumbnail=screen_picture(source["thumbnail"]))
                if isinstance(source, dict) and "thumbnail" in source and TEXT(source.get("id")).startswith(u"screen:")
                else source for source in value["sources"]])
        return value

    def download(self, part):
        """PART with a leftover's number counted from the first one this pass was given."""
        path = part.get("savePath")
        slow = SLOW_DOWNLOAD.search(path) if isinstance(path, TEXT) else None
        if not slow:
            return part
        number = int(slow.group(1) or 0)
        if self.first_slow is None:
            self.first_slow = number
        name = u"api-test-slow<first%+d>.bin" % (number - self.first_slow)
        part = dict(part, savePath=path[:slow.start()] + name)
        if part.get("filename") == slow.group(0):
            part["filename"] = name
        return part

    # spec: electron/runtime/host/EHWindow.m describeRequest: -- the id is an object's hash, which is its address, and
    #       WebKit makes a new request where an old one was. So an id that comes back, after another, for another URL
    #       or for a stage it has had, is a new request's; one that every request had would come back at once
    def web_request(self, ident, part):
        known = self.requests.setdefault(json.dumps(ident), [0, part.get("url"), []])
        if self.latest != ident and known[2] and (known[1] != part.get("url") or part.get("stage") in known[2]):
            known[0] += 1
            known[2] = []
        known[1] = part.get("url")
        known[2].append(part.get("stage"))
        self.latest = ident
        return [ident, known[0]] if known[0] else ident


def extra_parts(frames):
    """Which of fd3.out's FRAMES say only that some of a body the server wrote at once has come: how many reads that
    takes is up to the kernel. Each must count up, and say what the next report left in says. A body that takes longer
    still has every report compared."""
    received, reports, extra = {}, collections.defaultdict(list), set()
    for at, frame in enumerate(frames):
        part = payload(frame)
        if frame.get("n") != "download.updated":
            continue
        ident, count, total = json.dumps(part.get("downloadId")), part.get("receivedBytes"), part.get("totalBytes")
        partial = False
        if isinstance(count, INTEGERS) and isinstance(total, INTEGERS):
            # spec: electron/upstream/tests/app/server.js /download -- 65536 bytes in one response.end()
            partial = total == 65536 and received.get(ident, 0) < count < total
            received[ident] = count
        reports[ident].append((at, partial, json.dumps(dict(frame, p=dict(part, receivedBytes=0)), sort_keys=True)))
    for some in reports.values():
        kept = None
        for at, partial, says in reversed(some):
            if partial and says == kept:
                extra.add(at)
            else:
                kept = says
    return extra


def overtaken_loads(streams, notes=None):
    """{stream: the frames to leave out} for a history load that showed before the next history command replaced it.

    spec: electron/upstream/tests/app/suites/11-web-contents.js "navigation history moves back and forward" -- its wait
          for the load going back ends at once, on the replay of an earlier load's events, so goForward runs into it.
          If Node answers the load's protocol.request after it sends goForward, the load fails unseen (4 of G1's 5
          passes); if before, its page shows, runs its preload and then fails with the same -999, and the page after it
          is asked for again (1 of 5). Only which came first differs, so what the page added is left out: when every
          frame of it is there, in order, and is what the next load made.

    NOTES, a list, is given what compare says of each history load that was replaced: whether it showed is no fault, but
    if it does so far more often after a change than before, the host takes Node's messages at another pace.
    """
    out, into, bridge = streams["fd3.out"], streams["fd3.in"], streams["bridge.jsonl"]
    dropped = dict((stream, set()) for stream in STREAMS)

    def event(frame, name, window=None, url=None):
        part = payload(frame)
        return (frame.get("n") == name and (window is None or part.get("windowId") == window)
                and (url is None or part.get("url") == url))

    def where(frames, wanted, start=0, end=None):
        return [at for at in range(start, len(frames) if end is None else end) if wanted(frames[at])]

    commands = dict((json.dumps(frame["id"]), at) for at, frame in enumerate(into)
                    if frame.get("m") == "window.navigation" and "id" in frame
                    and payload(frame).get("what") in ("goBack", "goForward"))
    for failed in where(out, lambda frame: event(frame, "window.didFailLoad")):
        part = payload(out[failed])
        window, url = part.get("windowId"), part.get("url")
        if part.get("errorCode") != -999 or window is None or url is None:
            continue
        note = None

        started = where(out, lambda frame: event(frame, "window.willNavigate", window), 0, failed)
        shown = where(out, lambda frame: event(frame, "window.didNavigate", window), started[-1] if started else 0,
                      failed)
        again = where(out, lambda frame: event(frame, "window.willNavigate", window), failed)
        after = where(out, lambda frame: event(frame, "window.didNavigate", window), failed)
        if not started or not again or not after:
            continue
        target = payload(out[again[0]]).get("url")
        if payload(out[after[0]]).get("url") != target or again[0] > after[0]:
            continue
        replaced = [commands[json.dumps(frame["id"])] for frame in out[failed:after[0]]
                    if frame["t"] == "res" and json.dumps(frame["id"]) in commands
                    and isinstance(frame.get("r"), dict) and frame["r"].get("url") == target]
        first = where(out, lambda frame: event(frame, "protocol.request", None, url), started[-1],
                      shown[0] if shown else failed)
        second = where(out, lambda frame: event(frame, "protocol.request", None, target), again[0], after[0])
        if len(replaced) != 1 or len(first) != 1:
            continue

        def answers(request):
            ident = payload(out[request]).get("requestId")
            return where(into, lambda frame: frame.get("m") == "protocol.respond"
                         and payload(frame).get("requestId") == ident)
        if len(answers(first[0])) != 1:
            continue
        in_time = answers(first[0])[0] < replaced[0]
        if notes is not None:
            note = [u"%s replaced the load of %s, which Node had answered %s it: the page %s, " % (
                payload(into[replaced[0]])["what"], MADE_DIR.sub(u"<made>", PORT.sub(u"<port>", url)),
                u"before" if in_time else u"after", u"showed" if shown else u"did not show"), False]
            notes.append(note)
        if not in_time or len(shown) != 1 or payload(out[shown[0]]).get("url") != url or len(second) != 1:
            continue

        def alike(request):
            """What REQUEST and its answer say, but for its id."""
            told = [payload(out[request])] + [payload(into[at]) for at in answers(request)]
            return json.dumps([dict(one, requestId=None) for one in told], sort_keys=True)
        # the last time the page was asked for
        before = where(out, lambda frame: event(frame, "protocol.request", None, target), 0, second[0])
        if not before or len(answers(second[0])) != 1 or alike(second[0]) != alike(before[-1]):
            continue

        syncs = where(out, lambda frame: frame.get("m") == "ipc.rendererSync" and channel_of(payload(frame)) == SYNC)
        asks = where(bridge, lambda record: record["kind"] == "sendSync"
                     and channel_of(page_value(record)[1]) == SYNC)
        nth = [number for number, at in enumerate(syncs) if shown[0] < at < after[0]]
        if len(nth) != 1 or len(syncs) != len(asks) or payload(out[syncs[nth[0]]]).get("windowId") != window:
            continue
        made = [load_frames(streams, window, syncs, asks, number) for number in (nth[0], nth[0] + 1)]
        if not made[0] or not made[1] or made[0][1] != made[1][1]:
            continue
        if note:
            note[1] = True
        for stream, frames in made[0][0].items():
            dropped[stream].update(frames)
        dropped["fd3.out"].update([shown[0], second[0]])
        dropped["fd3.in"].update(answers(second[0]))
    return dropped


def load_frames(streams, window, syncs, asks, number):
    """({stream: the frames}, what they say) for what the preload of page load NUMBER sent and was sent, or None. SYNCS
    and ASKS are where each load starts in fd3.out and bridge.jsonl."""
    if number >= len(syncs):
        return None
    out, into, bridge = streams["fd3.out"], streams["fd3.in"], streams["bridge.jsonl"]
    found, says, reports = dict((stream, []) for stream in STREAMS), [], collections.defaultdict(int)

    def take(stream, at, label, value):
        said = [label, json.dumps(value, sort_keys=True)]
        found[stream].append(at)
        if FINDINGS in label:
            reports[stream] += 1
        # it may report twice, and Node may answer its two invokes in either order: see normalize
        if FINDINGS in label and says[-1:] == [said]:
            return
        if INVOKE_REPLY in label and says[-1:] > [said] and says[-1][0] == label:
            says.insert(-1, said)
        else:
            says.append(said)

    ends = syncs[number + 1:] + [len(out)]
    for at in range(syncs[number], ends[0]):
        channel = channel_of(payload(out[at]))
        if (out[at].get("m") or out[at].get("n") or "").startswith("ipc.") and channel in PRELOAD_SENDS \
                and payload(out[at]).get("windowId") == window:
            take("fd3.out", at, ["fd3.out", out[at]["t"], out[at].get("m") or out[at].get("n"), channel],
                 payload(out[at]))
    ident = json.dumps(out[syncs[number]].get("id"))
    for at, frame in enumerate(into):
        if frame["t"] == "res" and json.dumps(frame["id"]) == ident:
            take("fd3.in", at, ["fd3.in", SYNC], [frame.get("ok"), frame.get("r")])
    replies = [at for at, frame in enumerate(into) if frame.get("m") == "window.send"
               and payload(frame).get("windowId") == window and channel_of(payload(frame)) == INVOKE_REPLY]
    if len(replies) != 2 * len(syncs):
        return None
    for at in replies[2 * number:2 * number + 2]:
        take("fd3.in", at, ["fd3.in", INVOKE_REPLY], payload(into[at]))

    def is_preload(record):
        return record["kind"] == "script" and "window.__electronRuntime = {" in (record["text"] or "")

    starts = [at for at in range(asks[number]) if is_preload(bridge[at])]
    if not starts:
        return None
    view, sender = bridge[starts[-1]]["view"], bridge[asks[number]]["view"]
    take("bridge.jsonl", starts[-1], ["bridge.jsonl", "preload"], bridge[starts[-1]]["text"])
    replied = False
    for at in range(starts[-1] + 1, len(bridge)):
        record = bridge[at]
        if is_preload(record) and record["view"] == view:
            break
        reads, value = page_value(record)
        if record["kind"] in ("send", "sendSync") and record["view"] == sender and channel_of(value) in PRELOAD_SENDS:
            take("bridge.jsonl", at, ["bridge.jsonl", record["kind"], channel_of(value)], value)
        elif record["kind"] == "reply" and record["view"] == sender and not replied:
            replied = True
            take("bridge.jsonl", at, ["bridge.jsonl", "reply"], value)
        elif reads == "parts" and record["view"] == view and channel_of(value[1]) == INVOKE_REPLY:
            take("bridge.jsonl", at, ["bridge.jsonl", INVOKE_REPLY], value)
    if not all(reports[stream] in (1, 2) for stream in ("fd3.out", "bridge.jsonl")):
        return None
    return found, says


def passed_on(streams):
    """[(lane, whether the host passed on what it should)], from every frame there is, those left out too."""
    reports = dict((stream, 0) for stream in ("fd3.out", "bridge.jsonl"))
    replies = dict((stream, []) for stream in ("fd3.in", "bridge.jsonl"))
    for frame in streams["fd3.out"]:
        reports["fd3.out"] += channel_of(payload(frame)) == FINDINGS
    for frame in streams["fd3.in"]:
        if frame.get("m") == "window.send" and channel_of(payload(frame)) == INVOKE_REPLY:
            replies["fd3.in"].append(json.dumps(payload(frame), sort_keys=True))
    for record in streams["bridge.jsonl"]:
        reads, value = page_value(record)
        if record["dir"] == "in":
            reports["bridge.jsonl"] += channel_of(value) == FINDINGS
        elif reads == "parts" and channel_of(value[1]) == INVOKE_REPLY:
            replies["bridge.jsonl"].append(json.dumps(value[1], sort_keys=True))
    found = []
    if any(reports.values()):
        found.append((lane_name(FINDINGS, u"passed on"), reports["fd3.out"] == reports["bridge.jsonl"]))
    # spec: electron/runtime/js/electron/index.js __electron_invoke_reply -- Node answers the preload's two invokes as
    #       each settles, in either order; the page must get them in the order Node sent them
    if any(replies.values()):
        found.append((lane_name(INVOKE_REPLY, u"in the order Node sent them"),
                      replies["fd3.in"] == replies["bridge.jsonl"]))
    return found


def lane_name(*parts):
    return u" ".join(json.dumps(part)[1:-1] for part in parts if part)


def normalize(streams):
    """[(lane, frame, frame without its numbered names)], each stream's heartbeats as one frame. Two frames are the same when their text
    is: JSON with sorted keys, where 1, 1.0 and true all differ, as Python's == does not say."""
    host_kept = passed_on(streams)
    overtaken = overtaken_loads(streams)
    overtaken["fd3.out"] |= extra_parts(streams["fd3.out"])
    streams = dict((stream, [frame for at, frame in enumerate(streams[stream]) if at not in overtaken[stream]])
                   for stream in STREAMS)
    settled = Settled()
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

    # platform: preload.js -- it reports once its invokes have settled, and again at DOMContentLoaded if that is still
    #           to come, so a page load has one report or two that are alike. Both must be passed on: see passed_on
    reported = {}

    def is_second_report(stream, who, channel, value):
        if channel == SYNC:
            reported[(stream, who)] = None
        if channel != FINDINGS:
            return False
        said, last = json.dumps(value, sort_keys=True), reported.get((stream, who))
        reported[(stream, who)] = said if last is None else True
        return last == said

    # Node answers the preload's two invokes in either order: see passed_on
    answered = collections.defaultdict(list)

    def reply(lane, message):
        arguments = message.get("args")
        answered[lane].append((len(found), json.dumps(arguments[0]) if isinstance(arguments, list) and arguments
                               else None))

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
            part = payload(frame)
            if is_second_report(stream, about[2] if len(about) > 2 else None, channel_of(part), part):
                continue
            if frame.get("n") == "cookies.changed" and isinstance(part.get("cookie"), dict):
                # spec: electron/runtime/host/EHApp.m cookiesChanged: -- one notification may stand for several
                #       changes, and it then reports what was set before what was removed; each cookie's own events are
                #       in order either way
                about += tuple(part["cookie"].get(key) if isinstance(part["cookie"].get(key), TEXT) else u"?"
                               for key in ("domain", "name"))
            lane = lane_name(stream, frame["t"], *about)
            family = ((about[0] or "").split(".")[0], about[2] if about[0].startswith("ipc.") else None)
            frame = dict(frame)
            if "id" in frame:
                frame["id"] = mark("id", number if number else u"?%s" % json.dumps(frame["id"]))
            if stream == "fd3.out" and family[0] == "webRequest" and part.get("requestId") is not None:
                frame["p"] = dict(part, requestId=settled.web_request(part["requestId"], part))
            elif stream == "fd3.out" and family[0] == "download" and part:
                frame["p"] = settled.download(part)
            elif stream == "fd3.out" and frame["t"] == "res" and "r" in frame:
                frame["r"] = settled.result(about[0], frame["r"])
            elif stream == "fd3.in" and frame.get("m") == "safeStorage.decrypt" and "data" in part:
                frame["p"] = dict(part, data=settled.cipher(part["data"]))
            for key in ("p", "r"):
                if key in frame:
                    frame[key] = named(frame[key], family, lane)
            if stream == "fd3.in" and frame.get("m") == "window.send" and channel_of(part) == INVOKE_REPLY:
                reply(lane, part)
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
            channel, message = u"evaluate", value[1] if reads == "parts" else None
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
            if is_second_report("bridge.jsonl", view, channel if kind != "reply" else None, value):
                continue
            value = named(value, ("bridge", view), u"bridge.in")
        rest = dict((key, record[key]) for key in record if key not in ("seq", "dir", "kind", "view", "text"))
        lane = lane_name(u"bridge." + record["dir"], kind, channel, view)
        if kind == "script" and channel == INVOKE_REPLY:
            reply(lane, message)
        add(lane, dict(rest, text=[reads, value]))

    for lane, places in answered.items():
        number = 0
        while number + 1 < len(places):
            (one, first), (two, second) = places[number:number + 2]
            if (first, second) == ("2", "1"):
                found[one], found[two] = found[two], found[one]
            number += 2 if set((first, second)) == set(("1", "2")) else 1
    found += host_kept

    # Lanes are not compared with each other, but this order the host decides, and it was the same in every pass of G1.
    # A title comes when WebKit has read it, which was not
    for frame in streams["fd3.out"]:
        part, name = payload(frame), frame.get("n") or frame.get("m") or ""
        if part.get("windowId") is not None and (name in LOAD_EVENTS or name.startswith("ipc.")) \
                and channel_of(part) not in (HEARTBEAT, FINDINGS):
            add(lane_name(u"fd3.out loads and IPC in order", window(part["windowId"])),
                [name, part.get("url") if name in LOAD_EVENTS else channel_of(part)])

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


class Pass(collections.OrderedDict):
    """lanes() of one pass, with what overtaken_loads noted of it."""

    history = None
    reload_showed = False


def say_history(before, after):
    """Prints, for a person to judge, how each pass's replaced history loads went. It decides nothing."""
    shares = []
    for which, passes in (("before", before), ("after", after)):
        read = [(number, one.history) for number, one in enumerate(passes, 1)
                if getattr(one, "history", None) is not None]
        for number, notes in read:
            for text, used in notes or [(u"no load was replaced by goBack or goForward", None)]:
                if used is not None:
                    text += u"its frames left out" if used else u"nothing left out"
                print(json.dumps(u"history %s pass %d: %s" % (which, number, text))[1:-1])
        shares.append((len([1 for _, notes in read if any(used for _, used in notes)]), len(read)))
    if shares[0][1] or shares[1][1]:
        print("history: a page showed and was left out in %d of %d passes before, %d of %d after" % (
            shares[0] + shares[1]))


def reload_showed(streams):
    """Whether the page of a window.reload showed before a load of the same URL replaced it."""
    if not any(frame.get("m") == "window.reload" for frame in streams["fd3.in"]):
        return False
    shown, failed = {}, {}
    for frame in streams["fd3.out"]:
        part, name = payload(frame), frame.get("n")
        window, url = json.dumps(part.get("windowId")), part.get("url")
        if name == "window.willNavigate":
            if failed.pop(window, None) == (url,):
                return True
            shown[window] = False
        elif name == "window.didNavigate":
            shown[window] = True
        elif name == "window.didFailLoad" and part.get("errorCode") == -999 and shown.get(window):
            failed[window] = (url,)
    return False


def reload_note(before, after, varying):
    """What to tell a reader when suite 11's reload can be all that differs, or None. The verdict stays.

    It can when every lane that differs is one it changes, and none does once the passes whose reload showed are left out.
    A fault in those lanes that only such a pass has is not told apart from it.

    spec: electron/upstream/tests/app/suites/11-web-contents.js "reload fires a fresh load" -- its wait ends early, so the
          next loadURL replaces the reload, whose page may show first. It did so in none of G1's 5 passes, so there is no
          trace to make a rule from; these are the lanes that planting it in one of them changed.
    """
    lanes_ = set(lane for lane, _ in differing(before, after, varying))
    if not lanes_ or lanes_ - RELOAD_LANES:
        return None
    unshown = [[one for one in passes if not one.reload_showed] for passes in (before, after)]
    if not all(unshown) or differing(unshown[0], unshown[1], varying):
        return None
    return (u"only lanes that suite 11's \"reload fires a fresh load\" can change by chance; the reload's page showed in "
            u"%d of %d passes before and %d of %d after; without those passes nothing differs" % (
                len(before) - len(unshown[0]), len(before), len(after) - len(unshown[1]), len(after)))


def compare(before, after, varying):
    """The reasons AFTER is not BEFORE, each a list of lanes() results, as "lane ..." lines; none when it is."""
    say_history(before, after)
    return ["lane %s%s" % found for found in differing(before, after, varying)]


def differing(before, after, varying):
    """[(lane, what is wrong with it)]."""
    wrong = []
    unstable = set(varying_lanes(before))
    for lane in every_lane(before + after):
        if lane in unstable and lane not in varying:
            wrong.append((lane, " varies before the change and is not listed"))
            continue
        for number, one in enumerate(after, 1):
            got = one.get(lane, [])
            if lane not in unstable:
                want = before[0].get(lane, [])
                if [exact for exact, _ in want] != [exact for exact, _ in got]:
                    wrong.append((lane, ": after pass %d: %s" % (number, difference(want, got))))
                continue
            held = [set(loose for _, loose in earlier.get(lane, [])) for earlier in before]
            frames = set(loose for _, loose in got)
            for text, odd in (("a frame no earlier pass held", frames - set.union(*held)),
                              ("no frame every earlier pass held", set.intersection(*held) - frames)):
                if odd:
                    wrong.append((lane, ": after pass %d: %s: %s" % (number, text, shorten(min(odd)))))
    return wrong


def read_passes(directories):
    """([lanes() of each], [why each other could not be read])."""
    read, wrong = [], []
    for directory in directories:
        try:
            frames = read_frames(directory)
            one = Pass(lanes(normalize(frames)))
            one.history = []
            overtaken_loads(frames, one.history)
            one.reload_showed = reload_showed(frames)
            read.append(one)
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
    note = reload_note(before, after, varying)
    if note:
        print("NOTE %s" % note)
    say("FAIL", differences)
    if differences:
        return 1
    print("PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
