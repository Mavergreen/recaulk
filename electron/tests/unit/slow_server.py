# platform: host-agnostic -- Python 2.7: 10.9's /usr/bin/python runs this in the guest
# spec: download_race.m, window_race.m -- a loopback server: /redirect goes to /page, a small page, and any other path is
#       a resumable file whose first part arrives and whose rest never does, so a client always acts in the middle of it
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
except ImportError:
    from http.server import BaseHTTPRequestHandler, HTTPServer
    from socketserver import ThreadingMixIn

# platform: CFNetwork on 10.9 asks where a download goes once it has more than 8 KiB of it
FIRST = b"x" * 16384
SIZE = 512 * 1024
PAGE = b"<html><body>page</body></html>"


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/redirect":
            self.answer(302, {"Location": "/page", "Content-Length": "0"}, b"")
        elif self.path == "/page":
            self.answer(200, {"Content-Type": "text/html", "Content-Length": str(len(PAGE))}, PAGE)
        else:
            self.answer(200, {"Content-Type": "application/octet-stream", "Content-Length": str(SIZE),
                              "Content-Disposition": 'attachment; filename="slow.bin"',
                              "Accept-Ranges": "bytes", "ETag": '"slow"'}, FIRST)
            self.connection.recv(1)   # returns when the client hangs up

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
