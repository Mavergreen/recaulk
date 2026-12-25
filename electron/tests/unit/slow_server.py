# platform: host-agnostic -- Python 2.7: 10.9's /usr/bin/python runs this in the guest
# spec: download_race.m -- a loopback server with one resumable file that takes about half a second to arrive, as
#       electron/upstream/tests/app/server.js serves /slow-download, so a client can act while its data is on the way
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

CHUNK = b"x" * 16384
CHUNKS = 32


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Disposition", 'attachment; filename="slow.bin"')
        self.send_header("Content-Length", str(len(CHUNK) * CHUNKS))
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("ETag", '"slow"')
        self.end_headers()
        for _ in range(CHUNKS):
            self.wfile.write(CHUNK)
            time.sleep(0.015)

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
