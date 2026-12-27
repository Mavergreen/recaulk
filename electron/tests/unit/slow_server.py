# platform: host-agnostic -- Python 2.7: 10.9's /usr/bin/python runs this in the guest
# spec: download_race.m, window_race.m, engine.m, wk_bridge.m, wk_loads.m, wk_panels.m -- a loopback server. By path:
#         /redirect     goes to /page, and /redirect?ADDRESS there
#         / or /page... a small page
#         /sandboxed    a page whose policy gives it an origin of its own, and no prompt()
#         /box          the same, but with prompt(), so that it can be heard
#         /strict       a page whose policy forbids eval
#         /sjis         a page in Shift_JIS, which says U+3042
#         /nocontent, /resetcontent, /notmodified, /auth, /empty: an answer of that kind; /loop goes to itself; /hangup
#                       says nothing, and /latehang a second later; /refresh a page with a Refresh header, which goes to /page
#         /moves/PATH   a page whose script goes to /PATH, or to a place in it if that begins with #
#         /html?TEXT    a page of that text, percent-encoded
#         /unfinished   a page with an image that never arrives
#         /late         a small page, a second later
#         /cached/NAME  how many times it was asked for, which a cache may keep
#         /closed/NAME  "yes" once a client has hung up on /NAME, else "no"
#         /NAME         a resumable file. /whole.bin arrives; of any other the first part does and the rest never, so a
#                       client always acts in the middle of it. dated.bin has a Last-Modified. A request for a range of either gets all of the range.
"""usage: slow_server.py PORT_FILE SECONDS

Writes its port to PORT_FILE once it listens. Exits after SECONDS, or when the process that started it does.
"""
import os
import sys
import threading
import time

try:
    from BaseHTTPServer import BaseHTTPRequestHandler, HTTPServer
    from SocketServer import ThreadingMixIn
    from urllib import unquote
except ImportError:
    from http.server import BaseHTTPRequestHandler, HTTPServer
    from socketserver import ThreadingMixIn
    from urllib.parse import unquote

# platform: CFNetwork on 10.9 asks where a download goes once it has more than 8 KiB of it
FIRST = 16384
FILE = b"".join(("%07d\n" % i).encode("ascii") for i in range(64 * 1024))   # each part of it differs
PAGE = b"<html><body>page</body></html>"
PAGES = {
    "/sandboxed": ({"Content-Type": "text/html", "Content-Security-Policy": "sandbox allow-scripts"}, PAGE),
    "/box": ({"Content-Type": "text/html", "Content-Security-Policy": "sandbox allow-scripts allow-modals"}, PAGE),
    "/strict": ({"Content-Type": "text/html", "Content-Security-Policy": "script-src 'self'"}, PAGE),
    "/sjis": ({"Content-Type": "text/html; charset=Shift_JIS"}, b"<html><body>\x82\xa0</body></html>"),
}
ANSWERS = {   # status, headers, body; the length is added
    "/nocontent": (204, {}, b""), "/resetcontent": (205, {}, b""), "/notmodified": (304, {}, b""),
    "/auth": (401, {"WWW-Authenticate": 'Basic realm="unit"', "Content-Type": "text/html"}, PAGE),
    "/empty": (200, {"Content-Type": "text/html"}, b""), "/loop": (302, {"Location": "/loop"}, b""),
    "/refresh": (200, {"Content-Type": "text/html", "Refresh": "0; url=/page"}, PAGE),
}
closed = set()   # the names of files that a client hung up on
asked = {}       # times, by path


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.split("?")[0] == "/redirect":
            self.answer(302, {"Location": self.path.partition("?")[2] or "/page", "Content-Length": "0"}, b"")
        elif self.path == "/" or self.path.startswith("/page"):
            self.answer(200, {"Content-Type": "text/html", "Content-Length": str(len(PAGE))}, PAGE)
        elif self.path in ANSWERS:
            status, headers, body = ANSWERS[self.path]
            self.answer(status, dict(headers, **{"Content-Length": str(len(body))}), body)
        elif self.path == "/latehang":
            time.sleep(1)
            self.close_connection = True
        elif self.path == "/hold-until-closed":
            # No headers or body before the client cancels this provisional load.
            self.connection.recv(1)
            self.close_connection = True
        elif self.path == "/hangup":
            self.close_connection = True
        elif self.path.split("?")[0] in PAGES:
            headers, body = PAGES[self.path.split("?")[0]]
            self.answer(200, dict(headers, **{"Content-Length": str(len(body))}), body)
        elif self.path.startswith("/moves/"):
            to = self.path[len("/moves/"):].replace("%23", "#")
            body = ("<html><script>location = '%s'</script><body>and more</body></html>" % (to if to[0] == "#" else "/" + to)).encode("ascii")
            self.answer(200, {"Content-Type": "text/html", "Content-Length": str(len(body))}, body)
        elif self.path.startswith("/html?"):
            body = unquote(self.path.partition("?")[2]).encode("ascii")
            self.answer(200, {"Content-Type": "text/html", "Content-Length": str(len(body))}, body)
        elif self.path == "/unfinished":
            body = b"<html><body><img src='/never.bin'></body></html>"
            self.answer(200, {"Content-Type": "text/html", "Content-Length": str(len(body))}, body)
        elif self.path == "/late":
            time.sleep(1)
            self.answer(200, {"Content-Type": "text/html", "Content-Length": str(len(PAGE))}, PAGE)
        elif self.path.startswith("/cached/"):
            asked[self.path] = asked.get(self.path, 0) + 1
            body = str(asked[self.path]).encode("ascii")
            self.answer(200, {"Content-Type": "text/plain", "Cache-Control": "max-age=1000", "Content-Length": str(len(body))}, body)
        elif self.path.startswith("/closed/"):
            body = b"yes" if self.path[len("/closed/"):] in closed else b"no"
            self.answer(200, {"Content-Type": "text/plain", "Content-Length": str(len(body))}, body)
        else:
            name = self.path.lstrip("/")
            headers = {"Content-Type": "application/octet-stream", "Content-Length": str(len(FILE)),
                       "Content-Disposition": 'attachment; filename="%s"' % name,
                       "Accept-Ranges": "bytes", "ETag": '"%s"' % name}
            if name == "dated.bin":   # WebKit wants a date too before it offers to resume
                headers["Last-Modified"] = "Wed, 01 Jan 2020 00:00:00 GMT"
            wanted = self.headers.get("Range")   # bytes=N-
            if wanted:
                start = int(wanted[len("bytes="):].split("-")[0])
                headers["Content-Length"] = str(len(FILE) - start)
                headers["Content-Range"] = "bytes %d-%d/%d" % (start, len(FILE) - 1, len(FILE))
                self.answer(206, headers, FILE[start:])
            elif name == "whole.bin":
                self.answer(200, headers, FILE)
            else:
                self.answer(200, headers, FILE[:FIRST])
                try:
                    self.connection.recv(1)   # returns when the client hangs up
                finally:
                    closed.add(name)

    def answer(self, status, headers, body):
        self.send_response(status)
        for name, value in headers.items():
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)
        self.wfile.flush()

    # platform: a client that cancels resets the connection, which here is the usual end of a request
    def handle(self):
        try:
            BaseHTTPRequestHandler.handle(self)
        except EnvironmentError:
            pass

    def finish(self):
        try:
            BaseHTTPRequestHandler.finish(self)
        except EnvironmentError:
            pass

    def log_message(self, *args):
        pass


class Server(ThreadingMixIn, HTTPServer):
    daemon_threads = True


port_file, seconds = sys.argv[1], float(sys.argv[2])
parent = os.getppid()
server = Server(("127.0.0.1", 0), Handler)
thread = threading.Thread(target=server.serve_forever)
thread.daemon = True
thread.start()
with open(port_file + ".new", "w") as out:
    out.write("%d\n" % server.server_address[1])
os.rename(port_file + ".new", port_file)
end = time.time() + seconds
while time.time() < end and os.getppid() == parent:
    time.sleep(0.2)
