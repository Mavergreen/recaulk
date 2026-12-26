# platform: host-agnostic -- Python 2.7: 10.9's /usr/bin/python runs this in the guest; python3 runs it in the tests
# spec: run_panes.py -- the pages over http on loopback, over http on an address of this machine that is not loopback, and,
#       given a certificate, over TLS on that address
"""usage: pane_server.py PAGES STATE [--address ADDRESS] [--certificate PEM]

Writes STATE/origins, a JSON object with "loop", "http" and "https" (null where there is none), once all listen; appends one
JSON object a request to STATE/hits; serves until killed. ADDRESS replaces the address found. P0 needs one that is not
loopback, because WebKit lets a secure page load http from loopback (SecurityOrigin.cpp:90-105 at 9625.2.8.11.9.3).
"""
import json
import os
import posixpath
import socket
import ssl
import subprocess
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


def own_address():
    """This machine's address on a network, or None. Traffic to it stays on lo0, which the guest's filter skips."""
    probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        probe.connect(("192.0.2.1", 9))  # sends nothing: it only chooses a route
        found = probe.getsockname()[0]
    except (OSError, socket.error):
        found = "127.0.0.1"
    finally:
        probe.close()
    if not found.startswith("127."):
        return found
    try:
        listing = subprocess.Popen(["/sbin/ifconfig"], stdout=subprocess.PIPE).communicate()[0].decode("utf-8", "replace")
    except OSError:
        return None
    for line in listing.splitlines():
        words = line.split()
        if len(words) > 1 and words[0] == "inet" and not words[1].startswith("127."):
            return words[1]
    return None


class Handler(SimpleHTTPRequestHandler):
    extensions_map = dict(SimpleHTTPRequestHandler.extensions_map, **{".svg": "image/svg+xml", ".js": "text/javascript"})

    def translate_path(self, path):
        clean = posixpath.normpath(unquote(path.split("?")[0].split("#")[0]))
        return os.path.join(self.server.pages, *[part for part in clean.split("/") if part not in ("", ".", "..")])

    def parse_request(self):
        ok = SimpleHTTPRequestHandler.parse_request(self)
        if ok:
            with self.server.lock:
                with open(self.server.hits, "a") as hits:
                    hits.write(json.dumps({"origin": self.server.origin, "path": self.path}, sort_keys=True) + "\n")
        return ok

    def end_headers(self):
        # so that a fetch which fails did not fail for want of permission
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Cache-Control", "no-store")
        SimpleHTTPRequestHandler.end_headers(self)

    def log_message(self, *args):
        pass


class Server(ThreadingMixIn, HTTPServer):
    daemon_threads = True

    def server_bind(self):
        # HTTPServer's own asks the resolver for this machine's name, which can wait on a filtered network
        self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.socket.bind(self.server_address)
        self.server_address = self.socket.getsockname()
        self.server_name, self.server_port = self.server_address[:2]

    def handle_error(self, request, client):
        pass


def serve(pages, state, origin, address, certificate=None):
    server = Server((address, 0), Handler)
    server.pages, server.origin, server.lock = pages, origin, LOCK
    server.hits = os.path.join(state, "hits")
    if certificate:
        if hasattr(ssl, "SSLContext") and hasattr(ssl, "PROTOCOL_TLS_SERVER"):
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            context.load_cert_chain(certificate)
            server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
        else:
            server.socket = ssl.wrap_socket(server.socket, certfile=certificate, server_side=True,
                                            do_handshake_on_connect=False)
    thread = threading.Thread(target=server.serve_forever)
    thread.daemon = True
    thread.start()
    return "%s://%s:%d" % ("https" if certificate else "http", address, server.server_address[1])


LOCK = threading.Lock()


def main(arguments):
    pages, state = arguments[:2]
    options = dict(zip(arguments[2::2], arguments[3::2]))
    address = options.get("--address") or own_address()
    certificate = options.get("--certificate")
    origins = {"loop": serve(pages, state, "loop", "127.0.0.1"), "http": None, "https": None}
    if address:
        origins["http"] = serve(pages, state, "http", address)
        if certificate:
            try:
                origins["https"] = serve(pages, state, "https", address, certificate)
            except (OSError, IOError) as error:
                sys.stderr.write("pane_server: no TLS: %s\n" % error)
    with open(os.path.join(state, "origins.new"), "w") as out:
        json.dump(origins, out)
    os.rename(os.path.join(state, "origins.new"), os.path.join(state, "origins"))
    while True:
        threading.Event().wait(3600)


if __name__ == "__main__":
    main(sys.argv[1:])
