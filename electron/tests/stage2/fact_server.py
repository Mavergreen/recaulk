# platform: host-agnostic -- Python 2.7: 10.9's /usr/bin/python runs this in the guest; python3 runs it in the tests
# spec: electron/tests/stage2/run_facts.py -- two loopback origins that serve pages/, with what a row needs a page's headers to say
"""usage: fact_server.py PAGES STATE

Writes STATE/origins, a JSON object with "a" and "b", once both listen: 127.0.0.1 and localhost, which are two sites, since WebKit changes
the process between sites and a port is no part of one; serves until killed. A page's query may ask for
  csp=POLICY       a Content-Security-Policy
  charset=NAME     that name in its Content-Type
  open=1           Access-Control-Allow-Origin: *
and these are no files:
  /auth            wants a user and a password, takes any, and answers the user's name
  /download?bytes=N   an attachment of N bytes, sent in pieces so that there is progress to tell
  /ws              a WebSocket that says "hello"
"""
import base64
import hashlib
import json
import os
import posixpath
import sys
import threading
import time

try:
    from BaseHTTPServer import BaseHTTPRequestHandler, HTTPServer
    from SocketServer import ThreadingMixIn
    from urllib import unquote
    from urlparse import parse_qs
except ImportError:
    from http.server import BaseHTTPRequestHandler, HTTPServer
    from socketserver import ThreadingMixIn
    from urllib.parse import parse_qs, unquote

TYPES = {".html": "text/html", ".js": "text/javascript", ".png": "image/png", ".txt": "text/plain"}
PIECES = 20


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def answer(self, status, kind, body, **more):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        for name in sorted(more):
            self.send_header(name.replace("_", "-"), more[name])
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path, _, query = self.path.partition("?")
        asked = dict((name, values[0]) for name, values in parse_qs(query).items())
        more = {"Cache-Control": "max-age=0"}
        if "csp" in asked:
            more["Content-Security-Policy"] = asked["csp"]
        if "open" in asked:
            more["Access-Control-Allow-Origin"] = "*"
        if path == "/auth":
            return self.auth(more)
        if path == "/download":
            return self.download(int(asked["bytes"]))
        if path == "/ws":
            return self.socket()
        clean = [part for part in posixpath.normpath(unquote(path)).split("/") if part not in ("", ".", "..")]
        try:
            with open(os.path.join(self.server.pages, *clean), "rb") as page:
                body = page.read()
        except EnvironmentError:
            return self.answer(404, "text/plain", b"no such page", **more)
        kind = TYPES.get(os.path.splitext(clean[-1])[1], "application/octet-stream")
        if kind.startswith("text/"):
            kind += "; charset=" + asked.get("charset", "utf-8")
        self.answer(200, kind, body, **more)

    def auth(self, more):
        scheme, _, given = self.headers.get("Authorization", "").partition(" ")
        if scheme != "Basic":
            return self.answer(401, "text/plain", b"who", WWW_Authenticate='Basic realm="stage2"', **more)
        self.answer(200, "text/plain", base64.b64decode(given.encode("ascii")).partition(b":")[0], **more)

    def download(self, size):
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Disposition", 'attachment; filename="stage2.bin"')
        self.send_header("Content-Length", str(size))
        self.end_headers()
        for n in range(PIECES):
            self.wfile.write(b"x" * (size * (n + 1) // PIECES - size * n // PIECES))
            self.wfile.flush()
            time.sleep(0.05)

    def socket(self):
        key = self.headers.get("Sec-WebSocket-Key", "")
        # spec: RFC 6455 section 1.3
        accept = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode("ascii")).digest()).decode("ascii")
        self.wfile.write(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                          "Sec-WebSocket-Accept: %s\r\n\r\n" % accept).encode("ascii") + b"\x81\x05hello")
        self.wfile.flush()
        self.close_connection = True
        time.sleep(1)

    def log_message(self, *args):
        pass


class Server(ThreadingMixIn, HTTPServer):
    daemon_threads = True

    def server_bind(self):
        # platform: HTTPServer's own asks the resolver for this machine's name, which can wait on a filtered network
        self.socket.bind(self.server_address)
        self.server_address = self.socket.getsockname()
        self.server_name, self.server_port = self.server_address[:2]

    def handle_error(self, request, client):
        pass


def main(pages, state):
    origins = {}
    for name, host in (("a", "127.0.0.1"), ("b", "localhost")):
        server = Server(("127.0.0.1", 0), Handler)
        server.pages = pages
        thread = threading.Thread(target=server.serve_forever)
        thread.daemon = True
        thread.start()
        origins[name] = "http://%s:%d" % (host, server.server_port)
    path = os.path.join(state, "origins")
    with open(path + ".new", "w") as out:
        out.write(json.dumps(origins))
    os.rename(path + ".new", path)
    while True:
        threading.Event().wait(3600)


if __name__ == "__main__":
    main(*sys.argv[1:])
