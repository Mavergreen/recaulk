# platform: host-agnostic -- python 2.7 and python3 (tests/electron/trace-compare.sh runs it under both where both are)
# spec: electron/tests/trace/trace_compare.py -- a trace that recorded too little is INCOMPLETE, never PASS
import base64
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib

try:
    from StringIO import StringIO
except ImportError:
    from io import StringIO

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import trace_compare  # noqa: E402

COMPARER = os.path.join(HERE, "trace_compare.py")


def cmd(method, ident=None, **payload):
    frame = {"t": "cmd", "m": method, "p": payload}
    if ident is not None:
        frame["id"] = ident
    return frame


def call(method, ident, **payload):
    return {"t": "call", "id": ident, "m": method, "p": payload}


def evt(name, **payload):
    return {"t": "evt", "n": name, "p": payload}


def res(ident, result=None):
    return {"t": "res", "id": ident, "ok": True, "r": result}


def renderer(channel, window=1, **more):
    return evt("ipc.rendererAsync", windowId=window, channel=channel, args=[], mode="send", **more)


def page(kind, text, view=1):
    return {"dir": "in" if kind in ("send", "sendSync", "log", "preloadFailed") else "out", "kind": kind,
            "view": view, "text": text if text is None or not isinstance(text, dict) else json.dumps(text)}


def sent(channel, view=1):
    return page("send", {"channel": channel, "args": [], "mode": "send"}, view)


def dispatch(message, view=1):
    text = message if isinstance(message, type(u"")) else json.dumps(message)
    return page("script", u"(function(){ try { window.__electronRuntime && window.__electronRuntime.dispatch(%s); }"
                          u" catch(e) { } })()" % text, view)


class Run(object):
    """One pass of a small app: a window opens, its page says hello and the app answers."""

    def __init__(self):
        self.fd3_in = [cmd("window.create", windowId=1), cmd("window.state", 1, windowId=1, what="title"),
                       cmd("window.send", windowId=1, channel="hi", args=[])]
        self.fd3_out = [evt("app.ready"), res(1, "Title"), renderer("hello")]
        self.bridge = [sent("hello"), dispatch({"windowId": 1, "channel": "hi", "args": []})]
        self.raw = {}
        self.absent = []

    def write(self, where):
        os.mkdir(where)
        for name, frames in (("fd3.in", self.fd3_in), ("fd3.out", self.fd3_out)):
            with open(os.path.join(where, name), "wb") as out:
                for frame in frames:
                    text = frame if isinstance(frame, type(u"")) else json.dumps(frame)
                    out.write(text.encode("utf-8") + b"\n")
        with open(os.path.join(where, "bridge.jsonl"), "wb") as out:
            for seq, record in enumerate(self.bridge, 1):
                out.write(json.dumps(dict({"seq": seq}, **record)).encode("utf-8") + b"\n")
        for name, data in self.raw.items():
            with open(os.path.join(where, name), "wb") as out:
                out.write(data)
        for name in self.absent:
            os.remove(os.path.join(where, name))


class TraceCompare(unittest.TestCase):
    def setUp(self):
        self.top = tempfile.mkdtemp(prefix="trace-compare.")
        self.made = 0

    def tearDown(self):
        shutil.rmtree(self.top)

    def put(self, run):
        self.made += 1
        where = os.path.join(self.top, "pass%d" % self.made)
        run.write(where)
        return where

    def tool(self, *arguments):
        out, sys.stdout = sys.stdout, StringIO()
        try:
            code = trace_compare.main(list(arguments))
            return code, sys.stdout.getvalue().splitlines()
        finally:
            sys.stdout = out

    def compare(self, before, after, varying=""):
        listing = os.path.join(self.top, "varying")
        with open(listing, "w") as out:
            out.write(varying)
        arguments = ["compare", "--varying", listing, "--before"] + [self.put(run) for run in before]
        return self.tool(*(arguments + ["--after"] + [self.put(run) for run in after]))

    def expect(self, verdict, before, after, varying="", why=""):
        code, lines = self.compare(before, after, varying)
        text = "\n".join(lines)
        self.assertEqual(code, {"PASS": 0, "FAIL": 1, "INCOMPLETE": 2}[verdict], text)
        self.assertEqual(lines[-1].split(" ")[0], verdict, text)
        self.assertEqual([l for l in lines if l == "PASS"], ["PASS"] if verdict == "PASS" else [], text)
        self.assertIn(why, text)
        return lines

    def both(self, change_a, change_b):
        a, b = Run(), Run()
        change_a(a)
        change_b(b)
        return [a], [b]

    def test_the_same_trace_passes(self):
        self.expect("PASS", [Run(), Run()], [Run()])

    def test_empty_trace_is_incomplete(self):
        empty = Run()
        empty.fd3_in, empty.fd3_out, empty.bridge = [], [], []
        self.expect("INCOMPLETE", [empty], [empty], why="fd3.in is empty")
        for stream in ("fd3_in", "fd3_out", "bridge"):
            run = Run()
            setattr(run, stream, [])
            self.expect("INCOMPLETE", [run], [run], why="is empty")

    def test_missing_stream_is_incomplete(self):
        for name in ("fd3.in", "fd3.out", "bridge.jsonl"):
            run = Run()
            run.absent = [name]
            self.expect("INCOMPLETE", [Run()], [run], why="no %s" % name)
            self.expect("INCOMPLETE", [run], [Run()], why="no %s" % name)

    def test_truncated_last_frame_is_incomplete(self):
        for name in ("fd3.in", "fd3.out", "bridge.jsonl"):
            whole = self.put(Run())
            with open(os.path.join(whole, name), "rb") as stream:
                data = stream.read()
            for cut in (1, 5):
                run = Run()
                run.raw = {name: data[:-cut]}
                self.expect("INCOMPLETE", [Run()], [run], why="%s ends inside a frame" % name)

    def test_unreadable_frame_is_incomplete(self):
        for line in (u"{\"t\":", u"[1]", u"{\"t\":\"new\"}", u"{\"t\":\"cmd\"}", u"\"cmd\""):
            run = Run()
            run.fd3_in.insert(1, line)
            self.expect("INCOMPLETE", [Run()], [run], why="fd3.in line 2")

        for wrong in ({"kind": "sent"}, {"dir": "out"}, {"view": None}, {"view": "1"}):
            run = Run()
            run.bridge[0] = dict(run.bridge[0], **wrong)
            self.expect("INCOMPLETE", [Run()], [run], why="bridge.jsonl line 1")
        run = Run()
        del run.bridge[0]["text"]
        self.expect("INCOMPLETE", [Run()], [run], why="bridge.jsonl line 1")

    def test_one_sided_bridge_is_incomplete(self):
        for keep in (0, 1):
            run = Run()
            run.bridge = [run.bridge[keep]]
            self.expect("INCOMPLETE", [run], [run], why="bridge.jsonl records nothing")

    def test_only_heartbeats_is_incomplete(self):
        run = Run()
        run.bridge = [sent("__electron_heartbeat"), run.bridge[1]]
        run.fd3_out = run.fd3_out[:-1] + [renderer("__electron_heartbeat")]
        self.expect("INCOMPLETE", [run], [run], why="bridge.jsonl records nothing")

    def test_bridge_gap_is_incomplete(self):
        run = Run()
        run.bridge[1]["seq"] = 3
        self.expect("INCOMPLETE", [Run()], [run], why="seq")

    def test_bridge_behind_fd3_is_incomplete(self):
        run = Run()
        run.fd3_out.append(renderer("hello"))
        self.expect("INCOMPLETE", [run], [run], why="the bridge hook missed")
        run = Run()
        run.fd3_out.append(call("ipc.rendererSync", 1, windowId=1, channel="ask", args=[]))
        self.expect("INCOMPLETE", [run], [run], why="the bridge hook missed")

    def test_scripts_behind_fd3_is_incomplete(self):
        run = Run()
        run.fd3_in.append(cmd("window.executeJavaScript", 2, windowId=1, script="1"))
        run.fd3_out.append(res(2, "1"))
        self.expect("INCOMPLETE", [run], [run], why="the script hook missed")

    def test_library_trouble_or_crash_is_incomplete(self):
        for name in ("error.txt", "crash.txt"):
            run = Run()
            run.raw = {name: b"EHBridge has no -send:\n"}
            self.expect("INCOMPLETE", [Run()], [run], why="%s: EHBridge has no -send:" % name)

    def test_a_pass_against_itself_is_incomplete(self):
        where = self.put(Run())
        listing = os.path.join(self.top, "none")
        open(listing, "w").close()
        code, lines = self.tool("compare", "--varying", listing, "--before", where, "--after", where + "/.")
        self.assertEqual((code, lines[-1].split(" ")[0]), (2, "INCOMPLETE"))

    def test_key_order_is_ignored(self):
        def first(run):
            run.fd3_out.append(u'{"t":"evt","n":"a","p":{"x":1,"y":{"b":1,"c":2}}}')
            run.bridge.append(dispatch(u'{"channel":"k","args":[{"a":1,"b":2}]}'))

        def second(run):
            run.fd3_out.append(u'{"p":{"y":{"c":2,"b":1},"x":1},"n":"a","t":"evt"}')
            run.bridge.append(dispatch(u'{"args":[{"b":2,"a":1}],"channel":"k"}'))
        self.expect("PASS", *self.both(first, second))

    def test_key_order_does_not_number_ports(self):
        def says(text):
            def change(run):
                run.fd3_out.append(text)
            return change
        self.expect("PASS", *self.both(
            says(u'{"t":"evt","n":"a","p":{"x":"http://127.0.0.1:1000/","y":"http://127.0.0.1:2000/"}}'),
            says(u'{"t":"evt","n":"a","p":{"y":"http://127.0.0.1:2000/","x":"http://127.0.0.1:1000/"}}')))

    def test_keys_masked_alike_are_all_kept(self):
        def says(*keys):
            def change(run):
                run.fd3_out.append(evt("a", at=dict((key, 1) for key in keys)))
            return change
        self.expect("FAIL", *self.both(says("1766650000123", "1766650000124"), says("1766650000125")))

    def test_names_outside_ascii_are_printed(self):
        run = Run()
        run.fd3_out.append(evt(u"caf\u00e9"))
        self.expect("FAIL", [Run()], [run], why="caf\\u00e9")
        run.raw = {"crash.txt": u"signal 11 caf\u00e9\n".encode("utf-8")}
        self.expect("INCOMPLETE", [Run()], [run], why="signal 11 caf")

    def test_ids_map_by_first_use(self):
        def asks(*ids):
            def change(run):
                for ident in ids:
                    run.fd3_in.append(cmd("app.getLocale", ident))
            return change
        self.expect("PASS", *self.both(asks(7, 9), asks(3, 4)))
        self.expect("FAIL", *self.both(asks(7, 9), asks(3, 3)))

    def test_replies_are_matched_to_their_requests(self):
        def replies(first, second):
            def change(run):
                run.fd3_in += [cmd("app.getLocale", 7), cmd("app.getLocale", 9)]
                run.fd3_out += [res(first), res(second)]
            return change
        self.expect("FAIL", *self.both(replies(7, 9), replies(9, 7)), why="fd3.out res app.getLocale")
        self.expect("FAIL", *self.both(replies(7, 9), replies(7, 8)), why="res")

    def test_opaque_ids_map_across_lanes(self):
        def requests(first, second, finished):
            def change(run):
                for ident in (first, second):
                    run.fd3_out.append(evt("webRequest.event", stage="start", windowId=1, requestId=ident))
                run.fd3_out.append(evt("webRequest.done", windowId=1, requestId=finished))
            return change
        self.expect("PASS", *self.both(requests("880", "912", "912"), requests("41", "7", "7")))
        self.expect("FAIL", *self.both(requests("880", "912", "912"), requests("41", "7", "41")))

    def test_ports_paths_times_are_masked(self):
        def values(port, user, run_dir, suffix, ms, pid, date):
            def change(run):
                tmp = u"/private/var/folders/%s/T/guest-baseline.%s/tmp" % (user, run_dir)
                run.fd3_out.append(evt("window.didNavigate", windowId=1, url=u"http://127.0.0.1:%d/page" % port,
                                       referrer=u"http://localhost:%d/" % port))
                run.fd3_out.append(evt("download.done", savePath=u"%s/api-test-%s/file.zip" % (tmp, suffix),
                                       startedAt=ms, text=u"at %d" % ms, headers={"Date": date}))
                run.fd3_in.append(cmd("clipboard.write", 2, data={"text": u"api-test-%d" % pid}, pid=pid))
                run.fd3_out.append(res(2, {"processId": pid}))
            return change
        one = values(49231, u"ab/c_9x00gn", u"AbC123/run1", u"q8Zx1P", 1766650000123, 812,
                     u"Thu, 25 Dec 2026 08:06:40 GMT")
        two = values(50007, u"zz/7tk00gp", u"XyZ789/run4", u"0fGh2k", 1766659999001, 1290,
                     u"Thu, 25 Dec 2026 10:53:19 GMT")
        self.expect("PASS", *self.both(one, two))

    def test_pids_map_by_first_use(self):
        def started(*pids):
            def change(run):
                run.fd3_out.append(evt("processes", all=[{"pid": pid} for pid in pids]))
            return change
        self.expect("PASS", *self.both(started(812, 90), started(7, 8)))
        for a, b in (((8, 8), (8, 9)), ((812,), (0,)), ((812,), (-1,)), ((0,), (-1,)), ((812,), (True,))):
            self.expect("FAIL", *self.both(started(*a), started(*b)), why="fd3.out evt processes")

        def text(pid, name):
            def change(run):
                run.fd3_out.append(evt("clipboard", pid=pid, text=u"api-test-%d" % name))
            return change
        self.expect("PASS", *self.both(text(812, 812), text(7, 7)))
        self.expect("FAIL", *self.both(text(812, 812), text(7, 8)))
        self.expect("FAIL", *self.both(text(1, 812), text(1, 0)))

    def test_window_ids_are_compared_raw(self):
        def closed(window):
            def change(run):
                run.fd3_out.append(evt("window.closed", windowId=window))
                run.fd3_in.append(cmd("view.addToWindow", windowId=1, viewId=window))
            return change
        for other in (0, 6, u"5", None):
            self.expect("FAIL", *self.both(closed(5), closed(other)), why="lane fd3.out evt window.closed w5:")
        self.expect("PASS", *self.both(closed(5), closed(5)))

    def test_masked_values_are_numbered_across_lanes(self):
        def url(port):
            return u"http://127.0.0.1:%d/" % port

        def serves(first, second, swapped=False):
            def change(run):
                lanes = [evt("a", url=url(first)), evt("b", url=url(second))]
                run.fd3_out += lanes[::-1] if swapped else lanes
            return change
        self.expect("FAIL", *self.both(serves(1000, 2000), serves(1000, 1000)), why="fd3.out evt b")
        self.expect("PASS", *self.both(serves(1000, 2000), serves(3000, 4000)))
        # which lane went first is not compared, so it numbers nothing either
        self.expect("PASS", *self.both(serves(1000, 2000), serves(1000, 2000, swapped=True)))
        self.expect("PASS", *self.both(serves(1000, 1000), serves(1000, 1000, swapped=True)))

    def test_window_server_numbers_map_by_first_use(self):
        def sources(*names):
            def change(run):
                run.fd3_out.append(evt("desktop", sources=[{"id": name} for name in names]))
            return change
        self.expect("PASS", *self.both(sources("window:812:0", "window:90:0"), sources("window:7:0", "window:8:0")))
        self.expect("FAIL", *self.both(sources("window:812:0", "window:90:0"), sources("window:7:0", "window:7:0")))

    def test_masks_keep_what_differs(self):
        def urls(*names):
            def change(run):
                for name in names:
                    run.fd3_out.append(evt("window.didNavigate", windowId=1, url=name))
            return change
        for a, b in (((u"http://127.0.0.1:1000/", u"http://127.0.0.1:2000/"),
                      (u"http://127.0.0.1:1000/", u"http://127.0.0.1:1000/")),
                     ((u"http://127.0.0.1:1000/a",), (u"http://127.0.0.1:1000/b",)),
                     ((u"http://127.0.0.1:1000/",), (u"http://127.0.0.1/",)),
                     ((u"/var/folders/a/b/T/x",), (u"/var/folders/a/b/C/x",)),
                     ((u"/var/folders/a/b/T/x",), (u"/private/var/folders/a/b/T/x",))):
            self.expect("FAIL", *self.both(urls(*a), urls(*b)))

    def test_changed_value_fails(self):
        def reply(value):
            def change(run):
                run.fd3_out[1] = res(1, value)
            return change
        for a, b in (("Title", "Titel"), (True, 1), (1, 1.5), (0, None), (0, False), ("1", 1), ({}, [])):
            self.expect("FAIL", *self.both(reply(a), reply(b)), why="fd3.out res window.state w1")

    def test_changed_page_text_fails(self):
        def script(text):
            def change(run):
                run.bridge.append(page("script", text))
            return change
        self.expect("FAIL", *self.both(script("window.a=1"), script("window.a=2")), why="bridge.out script")
        self.expect("FAIL", *self.both(script("window.a=1"), script(None)), why="bridge.out script")

    def test_absent_raw_and_json_texts_differ(self):
        def says(kind, text):
            def change(run):
                if kind == "reply":
                    run.bridge.append(page("sendSync", {"channel": "ask"}))
                run.bridge.append(page(kind, text))
            return change
        for kind in ("send", "sendSync", "reply"):
            for a, b in ((None, u"null"), (u"abc", u'"abc"'), (u"", None), (u"", u'""')):
                self.expect("FAIL", *self.both(says(kind, a), says(kind, b)), why="%s" % kind)
                self.expect("PASS", *self.both(says(kind, a), says(kind, a)))

    def test_a_raw_line_separator_in_a_script_fails(self):
        def says(text):
            def change(run):
                run.bridge.append(dispatch(text))
            return change
        self.expect("FAIL", *self.both(says(u'{"channel":"u","args":["\\u2028"]}'),
                                       says(u'{"channel":"u","args":["\u2028"]}')))

    def test_a_repeated_key_fails(self):
        def says(text):
            def change(run):
                run.fd3_out.append(text)
            return change
        self.expect("FAIL", *self.both(says(u'{"t":"evt","n":"a","p":{"windowId":1}}'),
                                       says(u'{"t":"evt","n":"a","p":{"windowId":1,"windowId":1}}')))

    def test_a_message_to_another_page_fails(self):
        def to(view):
            def change(run):
                run.bridge += [dispatch({"channel": "x"}, 1), dispatch({"channel": "x"}, 2),
                               dispatch({"channel": "y"}, view)]
            return change
        self.expect("FAIL", *self.both(to(1), to(2)))

    def test_missing_frame_fails(self):
        def drop(run):
            run.fd3_out.pop(0)
        self.expect("FAIL", *self.both(lambda run: None, drop), why="lane fd3.out evt app.ready")
        self.expect("FAIL", *self.both(drop, lambda run: None), why="lane fd3.out evt app.ready")

        def twice(run):
            run.fd3_out.append(evt("app.ready"))
        self.expect("FAIL", *self.both(twice, lambda run: None), why="1 frame")

    def test_reordered_in_lane_fails(self):
        def order(*urls):
            def change(run):
                for url in urls:
                    run.fd3_out.append(evt("window.didNavigate", windowId=1, url=url))
            return change
        self.expect("FAIL", *self.both(order("a", "b"), order("b", "a")), why="lane fd3.out evt window.didNavigate w1")

    def test_order_between_lanes_is_not_compared(self):
        def swapped(run):
            run.fd3_in.append(cmd("app.a", 5))
            run.fd3_in.append(cmd("app.b", 6))

        def other(run):
            run.fd3_in.append(cmd("app.b", 5))
            run.fd3_in.append(cmd("app.a", 6))
        self.expect("PASS", *self.both(swapped, other))

    LANE = "fd3.out evt window.resize w1"

    def resized(self, *widths):
        run = Run()
        run.fd3_out += [evt("window.resize", windowId=1, width=width) for width in widths]
        return run

    def test_stable_lane_must_match_exactly(self):
        before = [self.resized(1, 2), self.resized(1, 2)]
        self.expect("FAIL", before, [self.resized(2, 1)], varying=self.LANE + "\n", why="lane " + self.LANE)
        self.expect("PASS", before, [self.resized(1, 2)], varying=self.LANE + "\n")

    def test_varying_lane_not_listed_fails(self):
        before = [self.resized(1, 2), self.resized(2, 1)]
        self.expect("FAIL", before, [self.resized(1, 2)], why="lane %s varies" % self.LANE)
        self.expect("FAIL", before, [self.resized(1, 2)], varying="# " + self.LANE + "\n")

    def test_varying_lane_compares_the_frames_seen(self):
        before = [self.resized(1, 2, 3), self.resized(2, 1)]
        listed = "# why it varies\n" + self.LANE + "\n"
        self.expect("PASS", before, [self.resized(1, 2, 2)], varying=listed)
        self.expect("PASS", before, [self.resized(3, 2, 1)], varying=listed)
        self.expect("FAIL", before, [self.resized(1, 2, 4)], varying=listed, why="lane " + self.LANE)
        self.expect("FAIL", before, [self.resized(1, 3)], varying=listed, why="lane " + self.LANE)
        self.expect("FAIL", before, [self.resized(1, 2), Run()], varying=listed, why="lane " + self.LANE)

    def test_varying_lane_ignores_which_request_was_which(self):
        def asked(count):
            run = Run()
            for ident in range(2, 2 + count):
                run.fd3_in.append(cmd("window.state", ident, windowId=1, what="title"))
            return run
        self.expect("PASS", [asked(1), asked(2)], [asked(3)], varying="fd3.in cmd window.state w1\n")

    def test_compare_says_how_much_is_listed_as_varying(self):
        before = [self.resized(1, 2), self.resized(2, 1)]
        gone = "fd3.out evt gone"
        lines = self.expect("PASS", before, [self.resized(1, 2)],
                            varying="# note\n%s\nfd3.out evt app.ready\n%s\n" % (self.LANE, gone))
        self.assertIn("3 lanes are listed as varying, 1 of them in no pass; the others hold 9 of 33 frames (27.3%)", lines)
        self.assertIn("0 lanes are listed as varying, 0 of them in no pass; the others hold 0 of 27 frames (0.0%)",
                      self.expect("PASS", [Run(), Run()], [Run()]))

    def test_every_after_pass_is_compared(self):
        self.expect("FAIL", [Run()], [Run(), self.resized(1)], why=self.LANE)

    def test_heartbeats_are_dropped(self):
        def beats(count):
            def change(run):
                for _ in range(count):
                    run.bridge.insert(0, sent("__electron_heartbeat"))
                    run.fd3_out.append(renderer("__electron_heartbeat"))
            return change
        self.expect("PASS", *self.both(beats(1), beats(4)))
        self.expect("PASS", *self.both(beats(0), beats(0)))

    def test_losing_every_heartbeat_fails(self):
        def beats(on_bridge, on_fd3):
            def change(run):
                run.bridge += [sent("__electron_heartbeat")] * on_bridge
                run.fd3_out += [renderer("__electron_heartbeat")] * on_fd3
            return change
        self.expect("FAIL", *self.both(beats(2, 2), beats(2, 0)), why="lane fd3.out heartbeat")
        self.expect("FAIL", *self.both(beats(2, 2), beats(0, 0)), why="lane bridge.jsonl heartbeat")
        self.expect("FAIL", *self.both(beats(2, 0), beats(2, 2)), why="lane fd3.out heartbeat")

    def test_sync_replies_belong_to_their_question(self):
        def asks(first, second):
            def change(run):
                for ident, channel in ((1, "a"), (2, "b")):
                    run.fd3_out.append(call("ipc.rendererSync", ident, windowId=1, channel=channel, args=[]))
                    run.fd3_in.append(res(ident, channel))
                run.bridge += [page("sendSync", {"channel": "a"}), page("sendSync", {"channel": "b"}),
                               page("reply", {"value": second}), page("reply", {"value": first})]
            return change
        self.expect("FAIL", *self.both(asks(1, 2), asks(2, 1)), why="bridge.out reply a view1")

    def test_a_nested_reply_answers_the_inner_question(self):
        run = Run()
        run.bridge += [page("sendSync", {"channel": "a"}), page("sendSync", {"channel": "b"}),
                       page("reply", {"value": "inner"}), page("reply", {"value": "outer"})]
        found = trace_compare.lanes(trace_compare.normalize(trace_compare.read_frames(self.put(run))))
        for channel, value in (("a", "outer"), ("b", "inner")):
            self.assertIn(value, found[u"bridge.out reply %s view1" % channel][0][0])

    # What differed among the five traced passes of guest run G1 (51867871824), each with a change that must still fail

    def answers(self, method, *results):
        """A run whose app asks METHOD once for each of RESULTS, and is answered with it."""
        run = Run()
        for ident, result in enumerate(results, 50):
            run.fd3_in.append(cmd(method, ident))
            run.fd3_out.append(res(ident, result))
        return run

    def test_idle_seconds_are_masked(self):
        def idle(*seconds):
            return [self.answers("power.getSystemIdleTime", *seconds)]
        self.expect("PASS", idle(400, 400), idle(881, 882))
        for other in (0, -1, 400000, 400.5, "400", None, True):
            self.expect("FAIL", idle(400, 400), idle(400, other), why="power.getSystemIdleTime")
        self.expect("FAIL", [self.answers("power.other", 400)], [self.answers("power.other", 401)])

    def test_ciphertexts_are_numbered(self):
        def stored(first, second, opened):
            run = self.answers("safeStorage.encrypt", *[base64.b64encode(text).decode("ascii")
                                                       for text in (first, second)])
            run.fd3_in.append(cmd("safeStorage.decrypt", 90, data=base64.b64encode(opened).decode("ascii")))
            return [run]
        a, b, c, d = b"a" * 32, b"b" * 48, b"c" * 32, b"d" * 48
        self.expect("PASS", stored(a, b, b), stored(c, d, d))
        self.expect("FAIL", stored(a, b, b), stored(c, d, c), why="fd3.in cmd safeStorage.decrypt")
        self.expect("FAIL", stored(a, b, b), stored(c, d, b"e" * 48), why="fd3.in cmd safeStorage.decrypt")
        self.expect("FAIL", stored(a, a, a), stored(c, b"d" * 32, c), why="fd3.out res safeStorage.encrypt")
        for wrong in (b"d" * 64, b"plain", b""):
            self.expect("FAIL", stored(a, b, a), stored(c, wrong, c), why="fd3.out res safeStorage.encrypt")

    @staticmethod
    def pdf(tag=b"BZPGEM", second=None, day=b"20261226003125Z00'00'", ident=b"d8" * 16, page=b"q Q", off=0, more=0,
            gap=b"\0" * 16):
        objects = [b"<< /BaseFont /%s+Times-Roman >>" % tag, None, None, b"(D:%s)" % day]
        font = b"true" + struct.pack(">HHHH", 1, 0, 0, 0) + b"name" + struct.pack(">LLL", 0, 28 + len(gap), 21)
        packed = zlib.compress(font + gap + b" " + (second or tag) + b"+Times-Roman" + page)
        objects[1] = b"<< /Length 3 0 R /Filter /FlateDecode >>\nstream\n" + packed + b"\nendstream"
        objects[2] = b"%d" % (len(packed) + more)
        text, places = b"%PDF-1.3\n", []
        for number, thing in enumerate(objects, 1):
            places.append(len(text) + off)
            text += b"%d 0 obj\n%s\nendobj\n" % (number, thing)
        start = len(text)
        text += b"xref\n0 5\n0000000000 65535 f \n" + b"".join(b"%010d 00000 n \n" % place for place in places)
        text += b"trailer\n<< /Size 5 /ID [ <%s>\n<%s> ] >>\nstartxref\n%d\n%%%%EOF\n" % (ident, ident, start)
        return {"pdf": base64.b64encode(text).decode("ascii")}

    def test_what_quartz_makes_up_in_a_pdf_is_masked(self):
        def printed(**parts):
            return [self.answers("window.printToPDF", self.pdf(**parts))]
        one = printed()
        self.expect("PASS", one, printed(tag=b"QRSTUV", day=b"20261226004131Z00'00'", ident=b"41" * 16,
                                       gap=b"\x20\xe7\x42\x7a\xff\x7f" + b"\0" * 10))
        for wrong in (dict(page=b"q  Q"), dict(tag=b"QRSTUV", second=b"ABCDEF"), dict(day=b""), dict(off=1),
                      dict(more=1), dict(ident=b"41"), dict(gap=b"\0" * 20)):
            self.expect("FAIL", one, printed(**wrong), why="fd3.out res window.printToPDF")
        self.expect("FAIL", one, [self.answers("window.printToPDF", {"pdf": ""})])
        self.expect("FAIL", one, [self.answers("window.printToPDF", {})])

    @staticmethod
    def png(width=100, height=100, spots=(), kind=2, filtered=0):
        size = {2: 3, 6: 4}[kind]
        rows = [bytearray(b"\x40" * (width * size)) for _ in range(height)]
        for x, y in spots:
            rows[y][x * size] = 200
        data, above = bytearray(), bytearray(width * size)
        for row in rows:
            data.append(filtered)
            for x, value in enumerate(row):
                left = row[x - size] if x >= size else 0
                corner = above[x - size] if x >= size else 0
                near = sorted(((abs(above[x] - corner), 0, left), (abs(left - corner), 1, above[x]),
                               (abs(left + above[x] - 2 * corner), 2, corner)))[0][2]
                data.append((value - (0, left, above[x], (left + above[x]) // 2, near)[filtered]) & 255)
            above = row

        def chunk(name, body):
            return struct.pack(">I", len(body)) + name + body + struct.pack(">I", zlib.crc32(name + body) & 0xffffffff)
        head = struct.pack(">IIBBBBB", width, height, 8, kind, 0, 0, 0)
        return base64.b64encode(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", head) + chunk(b"IDAT", zlib.compress(bytes(data)))
                                + chunk(b"IEND", b"")).decode("ascii")

    def test_the_menu_bar_clock_and_the_dock_are_masked(self):
        def captured(**parts):
            return [self.answers("desktop.capture", {"png": self.png(**parts)})]

        def listed(name, **parts):
            return [self.answers("desktop.getSources", {"sources": [{"id": name, "thumbnail": self.png(**parts)}]})]
        clock, dock, window = (90, 1), (85, 95), (50, 50)
        for show in (captured, lambda **parts: listed("screen:1:0", **parts)):
            self.expect("PASS", show(), show(spots=[clock, dock]))
            for wrong in (dict(spots=[window]), dict(spots=[(10, 1)]), dict(spots=[(90, 5)]), dict(spots=[(85, 88)]),
                          dict(spots=[(70, 95)]), dict(spots=[(93, 95)]), dict(width=101), dict(height=99),
                          dict(kind=6)):
                self.expect("FAIL", show(), show(**wrong), why="fd3.out res desktop")
        for filtered in (1, 2, 3, 4):
            self.expect("PASS", captured(spots=[window]), captured(spots=[window, clock], filtered=filtered))
            self.expect("FAIL", captured(spots=[window]), captured(spots=[(51, 50)], filtered=filtered))
        for wrong in ("", None, "iVBORw0KGgo=", "%%%"):
            self.expect("FAIL", captured(), [self.answers("desktop.capture", {"png": wrong})])
        # a window's own picture holds neither
        self.expect("FAIL", listed("window:1:0"), listed("window:1:0", spots=[clock]))

    def test_leftover_downloads_only_shift_the_number(self):
        def saved(*names):
            run = Run()
            for name in names:
                run.fd3_out.append(evt("download.done", filename=name, savePath="/Users/v/Downloads/" + name))
            return [run]
        first = saved("api-test-slow.bin", "api-test-slow-1.bin", "api-test-slow-1.bin")
        self.expect("PASS", first, saved("api-test-slow-2.bin", "api-test-slow-3.bin", "api-test-slow-3.bin"))
        for wrong in (saved("api-test-slow-2.bin", "api-test-slow-2.bin", "api-test-slow-2.bin"),
                      saved("api-test-slow-2.bin", "api-test-slow-3.bin", "api-test-slow-4.bin"),
                      saved("api-test-slow-2.bin", "api-test-slow-3.bin", "api-test-slow.bin"),
                      saved("api-test-slow-2.bin", "api-test-slow-3.bin", "api-test-slow-3 2.bin")):
            self.expect("FAIL", first, wrong, why="fd3.out evt download.done")
        both = saved("api-test-slow-2.bin")
        both[0].fd3_out[-1]["p"]["filename"] = "api-test-slow.bin"
        self.expect("FAIL", saved("api-test-slow.bin"), both, why="fd3.out evt download.done")

    def test_a_small_download_may_come_in_parts(self):
        def progress(total, *received):
            run = Run()
            for count in received:
                run.fd3_out.append(evt("download.updated", downloadId=1, state="progressing", receivedBytes=count,
                                       totalBytes=total))
            return [run]
        whole = progress(65536, 0, 65536)
        self.expect("PASS", whole, progress(65536, 0, 65209, 65536))
        self.expect("PASS", whole, progress(65536, 0, 100, 65209, 65536))
        for wrong in ((0,), (65536,), (0, 65209), (0, 65536, 65209), (0, 200, 100, 65536), (0, 70000, 65536)):
            self.expect("FAIL", whole, progress(65536, *wrong), why="fd3.out evt download.updated")
        self.expect("FAIL", progress(524288, 0, 524288), progress(524288, 0, 65536, 524288))
        # it must say what the report after it says, but for the count
        for key, value in (("savePath", "/wrong"), ("paused", True), ("url", "wrong"), ("downloadId", 2)):
            wrong = progress(65536, 0, 65209, 65536)
            wrong[0].fd3_out[-2]["p"][key] = value
            self.expect("FAIL", whole, wrong, why="fd3.out evt download.updated")

    def test_cookies_are_ordered_one_by_one(self):
        def changed(*names):
            run = Run()
            for name, removed in names:
                run.fd3_out.append(evt("cookies.changed", removed=removed, cookie={"name": name, "domain": "d"}))
            return [run]
        usual = changed(("a", False), ("a", True), ("b", False), ("b", True))
        self.expect("PASS", usual, changed(("a", False), ("b", False), ("a", True), ("b", True)))
        for wrong in ((("a", True), ("a", False), ("b", False), ("b", True)),
                      (("a", False), ("b", False), ("b", True)),
                      (("a", False), ("a", True), ("b", False), ("b", True), ("b", True))):
            self.expect("FAIL", usual, changed(*wrong), why="fd3.out evt cookies.changed d")

    def test_a_request_id_may_be_used_again(self):
        def asked(*requests):
            run = Run()
            for ident, stage, url in requests:
                run.fd3_out.append(call("webRequest.dispatch", len(run.fd3_out), windowId=1, requestId=ident,
                                        stage=stage, url=url))
            return [run]
        usual = asked(("1", "before", "a"), ("2", "before", "b"), ("3", "before", "c"), ("4", "before", "a"))
        self.expect("PASS", usual, asked(("7", "before", "a"), ("8", "before", "b"), ("7", "before", "c"),
                                         ("8", "before", "a")))
        self.expect("PASS", usual, asked(("7", "before", "a"), ("8", "before", "b"), ("9", "before", "c"),
                                         ("7", "before", "a")))
        # one id for every request is no reuse
        self.expect("FAIL", usual, asked(("7", "before", "a"), ("7", "before", "b"), ("7", "before", "c"),
                                         ("7", "before", "a")), why="webRequest.dispatch")
        stages = asked(("1", "before", "a"), ("2", "before", "b"), ("1", "headers", "a"))
        self.expect("PASS", stages, asked(("8", "before", "a"), ("7", "before", "b"), ("8", "headers", "a")))
        self.expect("FAIL", stages, asked(("8", "before", "a"), ("7", "before", "b"), ("7", "headers", "a")))
        self.expect("FAIL", stages, asked(("8", "before", "a"), ("7", "before", "b"), ("9", "headers", "a")))

    PRELOAD = u"window.__electronRuntime = {}; /* the preload */"

    def loads(self, run, urls, replies=(1, 2), reports=1):
        """RUN with a page load for each of URLS: what the suites' preload sends, and what comes back."""
        for url in urls:
            ident = 100 + len(run.fd3_out)
            run.fd3_out.append(evt("window.didNavigate", windowId=1, url=url))
            self.preloads(run, ident, replies, reports)
        return run

    def preloads(self, run, ident, replies=(1, 2), reports=1):
        def sends(channel, **more):
            message = dict(channel=channel, args=[], **more)
            run.bridge.append(page("send", message))
            run.fd3_out.append(evt("ipc.rendererAsync", windowId=1, **message))
        run.bridge += [page("script", self.PRELOAD), page("sendSync", {"channel": "api-test-sync", "args": []}),
                       page("reply", {"value": "sync"})]
        run.fd3_out.append(call("ipc.rendererSync", ident, windowId=1, channel="api-test-sync", args=[]))
        run.fd3_in.append(res(ident, "sync"))
        sends("api-test-invoke", requestId=1)
        sends("api-test-invoke-throws", requestId=2)
        for number in replies:
            answer = dict(windowId=1, channel="__electron_invoke_reply", args=[number, number == 1, "text"])
            run.fd3_in.append(cmd("window.send", **answer))
            run.bridge.append(dispatch(answer))
        for _ in range(reports):
            sends("api-test-findings")

    def test_two_invokes_may_be_answered_in_either_order(self):
        usual = [self.loads(Run(), "ab")]
        for replies in ((2, 1), (1, 2)):
            self.expect("PASS", usual, [self.loads(self.loads(Run(), "a", replies), "b")])
        for replies in ((1,), (2,), (1, 1), (2, 2), (1, 2, 1), (1, 3)):
            self.expect("FAIL", usual, [self.loads(self.loads(Run(), "a", replies), "b")],
                        why="__electron_invoke_reply")
        # Node answers in either order, but the page must see the one Node chose
        swapped = self.loads(Run(), "ab")
        at = [n for n, record in enumerate(swapped.bridge) if "__electron_invoke_reply" in record["text"]]
        swapped.bridge[at[0]], swapped.bridge[at[1]] = swapped.bridge[at[1]], swapped.bridge[at[0]]
        self.expect("FAIL", usual, [swapped], why="in the order Node sent them")

    def test_a_preload_may_report_twice(self):
        usual = [self.loads(Run(), "ab")]
        self.expect("PASS", usual, [self.loads(self.loads(Run(), "a", reports=2), "b")])
        self.expect("PASS", [self.loads(Run(), "ab", reports=2)], usual)
        for reports in (0, 3):
            self.expect("FAIL", usual, [self.loads(self.loads(Run(), "a", reports=reports), "b")],
                        why="api-test-findings")
        # two reports that differ are two frames
        other = self.loads(self.loads(Run(), "a", reports=2), "b")
        at = [n for n, frame in enumerate(other.fd3_out) if frame.get("p", {}).get("channel") == "api-test-findings"]
        other.fd3_out[at[1]] = evt("ipc.rendererAsync", windowId=1, channel="api-test-findings", args=[1])
        self.expect("FAIL", usual, [other], why="api-test-findings")
        # one of two that the host does not pass on
        once = self.loads(self.loads(Run(), "a", reports=2), "b")
        del once.fd3_out[at[1]]
        self.expect("FAIL", usual, [once], why="api-test-findings passed on")

    def history(self, committed, spoil=lambda run: None):
        """A page goes back and at once forward. COMMITTED: Node answered the load going back in time for it to show."""
        run = self.loads(Run(), "a")

        def asks(ident, url):
            run.fd3_out.append(evt("protocol.request", requestId=ident, url=url, headers={}))

        def answer(ident, data):
            return cmd("protocol.respond", requestId=ident, data=data)

        def starts(url):
            run.fd3_out += [evt("window.willNavigate", windowId=1, url=url), evt("window.didStartLoading", windowId=1)]

        def went(what, ident, url):
            run.fd3_out.append(res(ident, {"ok": True, "url": url}))
            return cmd("window.navigation", ident, windowId=1, what=what)
        asks(4, "b")
        run.fd3_in.append(answer(4, "B"))
        self.loads(run, "b")
        starts("a")
        run.fd3_in.append(went("goBack", 60, "a"))
        asks(5, "a")
        failed = evt("window.didFailLoad", windowId=1, url="a", errorCode=-999)
        if committed:
            run.fd3_in.append(answer(5, "A"))
            run.fd3_out.append(evt("window.didNavigate", windowId=1, url="a"))
            self.preloads(run, 70, reports=2)
        run.fd3_out.append(failed)
        starts("b")
        run.fd3_in.append(went("goForward", 61, "b"))
        if committed:
            asks(6, "b")
            run.fd3_in.append(answer(6, "B"))
        else:
            run.fd3_in.append(answer(5, "A"))
        self.loads(run, "b")
        starts("c")
        asks(7, "c")
        run.fd3_in.append(answer(7, "C"))
        self.loads(run, "c")
        spoil(run)
        return [run]

    def test_a_history_load_may_show_before_the_next_one_replaces_it(self):
        usual = self.history(False)
        self.expect("PASS", usual, self.history(True))
        self.expect("PASS", self.history(True), usual)

        def drops(stream, wanted, nth=-1):
            def spoil(run):
                frames = getattr(run, stream)
                del frames[[n for n, frame in enumerate(frames) if wanted(frame)][nth]]
            return spoil

        def named(name, **parts):
            return lambda frame: (name in (frame.get("n"), frame.get("m"), frame.get("kind"))
                                  and all(frame["p"].get(key) == parts[key] for key in parts))
        for committed in (False, True):
            for stream, wanted in (("fd3_out", named("window.didNavigate", url="b")),
                                   ("fd3_out", named("protocol.request", url="c")),
                                   ("fd3_in", named("protocol.respond", data="C")),
                                   ("fd3_out", named("ipc.rendererSync")), ("bridge", named("script")),
                                   ("fd3_out", named("window.didFailLoad"))):
                self.expect("FAIL", usual, self.history(committed, drops(stream, wanted)))
        # what the overtaken load should have made is not all there
        for stream, wanted, nth in (("fd3_out", named("protocol.request", url="b"), 1),
                                    ("fd3_in", named("protocol.respond", data="B"), 1),
                                    ("fd3_out", named("ipc.rendererSync"), 2),
                                    ("fd3_out", named("ipc.rendererAsync", channel="api-test-invoke"), 2),
                                    ("bridge", named("reply"), 2)):
            self.expect("FAIL", usual, self.history(True, drops(stream, wanted, nth)))

    def overtaken(self, change):
        """The run whose page shows and is overtaken, after CHANGE(fd3.in, fd3.out, bridge): the frames from that page's
        first to the next page's first."""
        run = self.history(True)[0]

        def between(frames, starts):
            at = [n for n, frame in enumerate(frames) if starts(frame)]
            return at[2], at[3]
        parts = [(run.fd3_in, lambda frame: frame["t"] == "res" and frame.get("r") == "sync"),
                 (run.fd3_out, lambda frame: frame.get("n") == "window.didNavigate"),
                 (run.bridge, lambda frame: frame["text"] == self.PRELOAD)]
        cuts = [between(*part) for part in parts]
        pieces = [frames[start:end] for (frames, _), (start, end) in zip(parts, cuts)]
        change(*pieces)
        for (frames, _), (start, end), piece in zip(parts, cuts, pieces):
            frames[start:end] = piece
        return [run]

    @staticmethod
    def places(frames, channel):
        return [n for n, frame in enumerate(frames) if channel in json.dumps(frame).replace('\\"', '"')]

    def test_the_overtaken_load_loses_no_ipc(self):
        usual = self.history(False)
        self.expect("PASS", usual, self.overtaken(lambda into, out, bridge: None))

        def reports(made, passed_on):
            def change(into, out, bridge):
                for frames, count in ((bridge, made), (out, passed_on)):
                    at = self.places(frames, "api-test-findings")
                    frames[at[0]:at[-1] + 1] = [frames[at[0]]] * count
            return self.overtaken(change)
        self.expect("PASS", usual, reports(1, 1))
        self.expect("PASS", usual, reports(2, 2))
        for made, passed_on in ((2, 1), (6, 1), (3, 3)):
            self.expect("FAIL", usual, reports(made, passed_on), why="api-test-findings")

        def repeated(into, out, bridge):
            # the bridge has enough for check_whole, but not for this load
            at = self.places(out, "api-test-findings")
            del out[at[1]]
            bridge += [sent("elsewhere")] * 6
            out += [renderer("elsewhere")]
            out[at[0]:at[0]] = [out[at[0]]] * 5
        self.expect("FAIL", usual, self.overtaken(repeated), why="api-test-findings")

    def test_the_overtaken_load_is_in_order(self):
        usual = self.history(False)

        def swaps(stream, one, two):
            def change(*pieces):
                frames = pieces[stream]
                a, b = self.places(frames, one)[0], self.places(frames, two)[-1]
                frames[a], frames[b] = frames[b], frames[a]
            return self.overtaken(change)
        self.expect("FAIL", usual, swaps(2, "__electron_invoke_reply", "__electron_invoke_reply"),
                    why="in the order Node sent them")
        invoke, throws = '"api-test-invoke"', "api-test-invoke-throws"
        for stream in (1, 2):
            self.expect("FAIL", usual, swaps(stream, invoke, throws), why="window.didNavigate w1")

        def answers_swapped(into, out, bridge):
            for frames in (into, bridge):
                a, b = self.places(frames, "__electron_invoke_reply")
                frames[a], frames[b] = frames[b], frames[a]
        self.expect("PASS", usual, self.overtaken(answers_swapped))

        def reversed_bridge(into, out, bridge):
            bridge.reverse()
        self.expect("FAIL", usual, self.overtaken(reversed_bridge))

        def renamed(into, out, bridge):
            at = self.places(out, invoke)[0]
            out[at] = dict(out[at], n="ipc.rendererAsyncX")
        self.expect("FAIL", usual, self.overtaken(renamed))

    def test_the_request_after_the_overtaken_load_is_read(self):
        usual = self.history(False)

        def says(stream, name, key, value):
            def spoil(run):
                frames = [frame for frame in getattr(run, stream) if name in (frame.get("n"), frame.get("m"))
                          and frame["p"]["requestId"] == 6]
                frames[0]["p"][key] = value
            return self.history(True, spoil)
        for key, value in (("method", "POST"), ("headers", {"Accept": "x"}), ("scheme", "x")):
            self.expect("FAIL", usual, says("fd3_out", "protocol.request", key, value), why="protocol.request")
        for key, value in (("data", "X"), ("statusCode", 500), ("mimeType", "x"), ("headers", {"a": "b"})):
            self.expect("FAIL", usual, says("fd3_in", "protocol.respond", key, value), why="protocol.respond")

    def test_compare_says_which_history_loads_were_overtaken(self):
        # Run holds no history, and so is another trace
        lines = self.expect("FAIL", self.history(False) + self.history(True), self.history(True) + [Run()])
        first = "goForward replaced the load of a, which Node had answered "
        self.assertEqual([line for line in lines if line.startswith("history")], [
            "history before pass 1: " + first + "after it: the page did not show, nothing left out",
            "history before pass 2: " + first + "before it: the page showed, its frames left out",
            "history after pass 1: " + first + "before it: the page showed, its frames left out",
            "history after pass 2: no load was replaced by goBack or goForward",
            "history: a page showed and was left out in 1 of 2 passes before, 1 of 2 after"])

        def hidden(run):
            """Node answers first, yet the page never shows."""
            at = [n for n, frame in enumerate(run.fd3_in) if frame.get("m") == "protocol.respond"][1]
            run.fd3_in.insert(at - 1, run.fd3_in.pop(at))
        lines = self.expect("PASS", self.history(False), self.history(False, hidden))
        self.assertIn("history after pass 1: " + first + "before it: the page did not show, nothing left out", lines)

        def odd(run):
            run.fd3_out[[n for n, frame in enumerate(run.fd3_out) if frame.get("p", {}).get("requestId") == 6][0]][
                "p"]["method"] = "POST"
        lines = self.expect("FAIL", self.history(False), self.history(True, odd))
        self.assertIn("history after pass 1: " + first + "before it: the page showed, nothing left out", lines)

    def test_load_events_and_ipc_keep_their_order(self):
        def page_of(window, *names):
            made = []
            for name in names:
                made.append(call("ipc.rendererSync", 900 + window, windowId=window, channel="ask", args=[])
                            if name == "ask" else renderer("say", window) if name == "say"
                            else evt("window." + name, windowId=window, url="u"))
            return made

        def shown(*events):
            run = Run()
            run.bridge += [page("sendSync", {"channel": "ask"}), sent("say")] * 2
            run.fd3_out += events
            return [run]
        names = ("willNavigate", "didStartLoading", "didNavigate", "ask", "say", "didFinishLoad", "didFailLoad")
        usual = shown(*page_of(1, *names))
        self.expect("PASS", usual, usual)
        for at in range(len(names) - 1):
            swapped = names[:at] + (names[at + 1], names[at]) + names[at + 2:]
            self.expect("FAIL", usual, shown(*page_of(1, *swapped)), why="lane fd3.out loads and IPC in order w1")
        # two windows' events, titles, findings and heartbeats come when they come
        one, two = page_of(1, *names), page_of(2, *names)
        self.expect("PASS", shown(*(one + two)), shown(*(two + one)))
        for loose in (evt("window.pageTitleUpdated", windowId=1, title="t"), renderer("api-test-findings"),
                      renderer("__electron_heartbeat")):
            ends = [shown(*([loose] + one)), shown(*(one + [loose]))]
            for run, in ends:
                run.bridge += [sent("api-test-findings")]
            self.expect("PASS", *ends)

    def test_a_load_that_shows_and_then_fails_otherwise_still_fails(self):
        usual = self.history(False)

        def shows(run):
            at = [n for n, frame in enumerate(run.fd3_out) if frame.get("n") == "window.didFailLoad"][0]
            run.fd3_out.insert(at, evt("window.didNavigate", windowId=1, url="a"))
        self.expect("FAIL", usual, self.history(False, shows), why="window.didNavigate w1")

        def changes(name, key, value):
            def spoil(run):
                [frame for frame in run.fd3_out if frame.get("n") == name][-1]["p"][key] = value
            return spoil
        self.expect("FAIL", usual, self.history(True, changes("window.didFailLoad", "errorCode", -1001)),
                    why="window.didNavigate w1")

        def no_command(run):
            for frame in run.fd3_in:
                if frame.get("m") == "window.navigation":
                    frame["p"]["what"] = "reload"
        self.expect("FAIL", self.history(False, no_command), self.history(True, no_command),
                    why="window.didNavigate w1")

        def answered_late(run):
            at = [n for n, frame in enumerate(run.fd3_in) if frame.get("m") == "protocol.respond"][1]
            run.fd3_in.append(run.fd3_in.pop(at))
        self.expect("FAIL", usual, self.history(True, answered_late), why="window.didNavigate w1")

    def reloaded(self, showed, spoil=lambda run: None):
        """A page is reloaded, and loaded again at once. SHOWED: the reload's page showed before it was replaced."""
        run = self.loads(Run(), "a")
        starts = [evt("window.willNavigate", windowId=1, url="a"), evt("window.didStartLoading", windowId=1)]
        run.fd3_in.append(cmd("window.reload", windowId=1))
        run.fd3_out += starts
        if showed:
            self.loads(run, "a")
        run.fd3_out.append(evt("window.didFailLoad", windowId=1, url="a", errorCode=-999))
        run.fd3_in.append(cmd("window.loadURL", windowId=1, url="a", loadId=2))
        run.fd3_out += starts
        self.loads(run, "a")
        spoil(run)
        return run

    def test_a_reload_that_showed_is_said_to_be_perhaps_no_fault(self):
        note = "NOTE only lanes that suite 11's \"reload fires a fresh load\" can change by chance; the reload's page showed in "
        no, yes = self.reloaded(False), self.reloaded(True)
        first = evt("window.didNavigate", windowId=1, url="a")

        def shows_only(run):
            """The page showed, and was replaced before its preload ran."""
            run.fd3_out.insert([n for n, frame in enumerate(run.fd3_out) if frame.get("n") == "window.didFailLoad"][0], first)
        for before, after, counts in (([no, no], [no, yes], "0 of 2 passes before and 1 of 2 after"),
                                      ([no, yes], [no, no], "1 of 2 passes before and 0 of 2 after"),
                                      ([no], [no, self.reloaded(False, shows_only)], "0 of 1 passes before and 1 of 2 after")):
            counts += "; without those passes nothing differs"
            lines = self.expect("FAIL", before, after)
            self.assertEqual([line for line in lines if line.startswith("NOTE")], [note + counts])
            self.assertTrue(lines[lines.index(note + counts) + 1].startswith("FAIL "), lines)
        # the same lanes differ in a pass whose reload did not show, whatever another pass showed
        lost = self.reloaded(False, lambda run: run.fd3_out.remove(first))

        def elsewhere(run):
            [frame for frame in run.fd3_out if frame.get("n") == "window.didNavigate"][-1]["p"]["url"] = "b"
        wrong, both = self.reloaded(False, elsewhere), self.reloaded(True, elsewhere)
        for before, after in (([no], [lost]), ([no, no], [lost, yes]), ([no, yes], [lost, lost]), ([no, no], [wrong, both]),
                              # and with no pass left on one side, nothing shows that the rest is the same
                              ([no, no], [yes, yes]), ([yes, yes], [no, no])):
            self.assertFalse([line for line in self.expect("FAIL", before, after) if "NOTE" in line])
        # nothing differs, or something else does too
        self.assertFalse([line for line in self.expect("PASS", [yes], [yes]) if "NOTE" in line])

        def also(run):
            run.fd3_out.append(evt("window.closed", windowId=1))
        self.assertFalse([line for line in self.expect("FAIL", [no], [self.reloaded(True, also)]) if "NOTE" in line])

    def test_lanes_prints_the_varying_ones(self):
        a, b = self.put(self.resized(1, 2)), self.put(self.resized(2, 1))
        # Run holds 9 lanes of one frame each, and LANE two frames
        self.assertEqual(self.tool("lanes", a, b), (0, [
            self.LANE, "# 1 of 10 lanes varies, holding 4 of 22 frames (18.2%)"]))
        self.assertEqual(self.tool("lanes", a, a)[1], ["# 0 of 10 lanes vary, holding 0 of 22 frames (0.0%)"])
        self.assertEqual(self.tool("lanes", a), (2, ["INCOMPLETE one pass cannot show what varies"]))
        empty = Run()
        empty.bridge = []
        code, lines = self.tool("lanes", a, self.put(empty))
        self.assertEqual((code, lines[-1].split(" ")[0]), (2, "INCOMPLETE"))

    def test_the_program_exits_with_its_verdict(self):
        run = Run()
        run.fd3_out.append(evt(u"caf\u00e9"))
        cut = Run()
        cut.absent = ["fd3.in"]
        before = self.put(Run())
        for after, code, last in ((Run(), 0, b"PASS"), (run, 1, b"FAIL"), (cut, 2, b"INCOMPLETE")):
            child = subprocess.Popen([sys.executable, "-B", COMPARER, "compare", "--varying", os.devnull, "--before",
                                      before, "--after", self.put(after)], stdout=subprocess.PIPE)
            out = child.communicate()[0]
            self.assertEqual((child.returncode, out.splitlines()[-1].split(b" ")[0]), (code, last))

    def test_the_functions_the_plan_names(self):
        frames = trace_compare.read_frames(self.put(Run()))
        lanes = trace_compare.lanes(trace_compare.normalize(frames))
        self.assertIn(u"bridge.in send hello view1", lanes)
        self.assertEqual(trace_compare.compare([lanes], [lanes], set()), [])


if __name__ == "__main__":
    unittest.main()
