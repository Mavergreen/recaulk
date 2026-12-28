# platform: host-agnostic -- Python 2.7: 10.9's /usr/bin/python runs this in the guest; python3 runs it in the tests
# spec: run_panes.py -- all listeners bind to IPv4 loopback. P0 measures the secure context of the named origin.
"""usage: pane_server.py PAGES STATE [--address 127.0.0.1] [--certificate PEM]

Writes STATE/origins once listening, and logs requests in STATE/hits. The numeric
address option lets stand-in tests run without a hostname lookup.
"""
import json
import os
import posixpath
import socket
import ssl
import sys
import threading
import time

try:
    from BaseHTTPServer import HTTPServer
    from SimpleHTTPServer import SimpleHTTPRequestHandler
    from SocketServer import ThreadingMixIn
    from urllib import unquote
except ImportError:
    from http.server import HTTPServer, SimpleHTTPRequestHandler
    from socketserver import ThreadingMixIn
    from urllib.parse import unquote


def control_name(lookup=socket.getaddrinfo, timeout=15):
    # Run 52299282118 exhausted 3 s. Keep 5 of run_panes.py's 20 s for startup.
    clock = getattr(time, "monotonic", time.time)
    began = clock()
    # The trailing dot matters. See tests/electron/stage2.md. The guest
    # must independently report an insecure context and load the resources.
    name = "localhost."
    result = []

    def address(sockaddr):
        # Python 2.7 on 10.9 included %lo0 in the address. Python 3.15
        # returned a separate scope index. Never accept unscoped fe80::1.
        if sockaddr[0] == "fe80::1" and len(sockaddr) == 4 and sockaddr[3] and hasattr(socket, "if_nametoindex"):
            try:
                if sockaddr[3] == socket.if_nametoindex("lo0"):
                    return "fe80::1%lo0"
            except OSError:
                pass
        return sockaddr[0]

    def resolve():
        try:
            addresses = set(address(entry[4]) for entry in lookup(name, 80))
        except socket.error as error:
            result.append((None, "lookup failed (%s)" % error.errno))
            return
        detail = "addresses " + ", ".join(sorted(addresses)) if addresses else "no addresses"
        # Mavericks also returned ::1 and the link-local address on lo0.
        # Require the IPv4 listener and reject anything outside this set.
        local = "127.0.0.1" in addresses and addresses <= {"127.0.0.1", "::1", "fe80::1%lo0"}
        result.append((name if local else None, detail))

    worker = threading.Thread(target=resolve)
    worker.daemon = True
    worker.start()
    worker.join(timeout)
    if worker.is_alive():
        answer, detail = None, "timed out after %s s" % timeout
    elif result:
        answer, detail = result[0]
    else:
        answer, detail = None, "resolver exited without a result"
    sys.stderr.write("pane_server: %s %s (elapsed %.3f s)\n" % (name, detail, clock() - began))
    return answer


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
    address = "127.0.0.1"
    name = address if options.get("--address") == address else control_name()
    certificate = options.get("--certificate")
    origins = {"loop": serve(pages, state, "loop", "127.0.0.1"), "http": None, "https": None}
    if name:
        local = serve(pages, state, "http", address)
        origins["http"] = local.replace(address, name, 1)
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
