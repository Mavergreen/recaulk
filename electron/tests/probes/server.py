# platform: host-agnostic -- Python 2.7: 10.9's /usr/bin/python runs this in the guest; python3 runs it in the tests
# spec: run-probes.sh -- two loopback origins, A and B, serving one pages/ directory and recording every request
"""usage: server.py PAGES PORTS HITS

Writes "PORT_A PORT_B" to PORTS once both origins listen, appends one JSON object per request to HITS, and
serves until killed.
"""
import json
import os
import posixpath
import sys
import threading

try:
    from BaseHTTPServer import HTTPServer
    from SimpleHTTPServer import SimpleHTTPRequestHandler
    from SocketServer import ThreadingMixIn
    from urllib import unquote
except ImportError:
    from http.server import HTTPServer, SimpleHTTPRequestHandler
    from socketserver import ThreadingMixIn
    from urllib.parse import unquote

pages, ports_file, hits_file = sys.argv[1], sys.argv[2], sys.argv[3]
lock = threading.Lock()


class Handler(SimpleHTTPRequestHandler):
    def translate_path(self, path):
        clean = posixpath.normpath(unquote(path.split("?")[0].split("#")[0]))
        return os.path.join(pages, *[part for part in clean.split("/") if part not in ("", ".", "..")])

    def parse_request(self):
        ok = SimpleHTTPRequestHandler.parse_request(self)
        if ok:
            hit = {"origin": self.server.origin, "method": self.command, "path": self.path}
            with lock:
                with open(hits_file, "a") as hits:
                    hits.write(json.dumps(hit, sort_keys=True) + "\n")
        return ok

    def log_message(self, *args):
        pass


class Server(ThreadingMixIn, HTTPServer):
    daemon_threads = True


servers = []
for origin in ("A", "B"):
    server = Server(("127.0.0.1", 0), Handler)
    server.origin = origin
    servers.append(server)
    thread = threading.Thread(target=server.serve_forever)
    thread.daemon = True
    thread.start()
with open(ports_file + ".new", "w") as ports:
    ports.write("%d %d\n" % tuple(s.server_address[1] for s in servers))
os.rename(ports_file + ".new", ports_file)
while True:
    threading.Event().wait(3600)
