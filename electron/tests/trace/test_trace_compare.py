# platform: host-agnostic -- python 2.7 and python3 (tests/electron/trace-compare.sh runs it under both where both are)
# spec: electron/tests/trace/trace_compare.py -- a trace that recorded too little is INCOMPLETE, never PASS
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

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
        self.assertIn("3 lanes are listed as varying, 1 of them in no pass; the others hold 9 of 30 frames (30.0%)", lines)
        self.assertIn("0 lanes are listed as varying, 0 of them in no pass; the others hold 0 of 24 frames (0.0%)",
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

    def test_lanes_prints_the_varying_ones(self):
        a, b = self.put(self.resized(1, 2)), self.put(self.resized(2, 1))
        # Run holds 8 lanes of one frame each, and LANE two frames
        self.assertEqual(self.tool("lanes", a, b), (0, [
            self.LANE, "# 1 of 9 lanes varies, holding 4 of 20 frames (20.0%)"]))
        self.assertEqual(self.tool("lanes", a, a)[1], ["# 0 of 9 lanes vary, holding 0 of 20 frames (0.0%)"])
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
