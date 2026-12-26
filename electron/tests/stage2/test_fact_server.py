# platform: host-agnostic -- GUEST_PYTHON also runs the server as the guest does
# spec: electron/tests/stage2/fact_server.py -- each header a row rests on is sent, on loopback alone
import base64
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
PYTHON = os.environ.get("GUEST_PYTHON", sys.executable)


class ServerTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="test-fact-server.")
        self.addCleanup(shutil.rmtree, self.dir)
        with open(os.path.join(self.dir, "page.html"), "w") as page:
            page.write("<p>page")
        server = subprocess.Popen([PYTHON, "-B", os.path.join(HERE, "fact_server.py"), self.dir, self.dir])
        self.addCleanup(server.wait)
        self.addCleanup(server.kill)
        path = os.path.join(self.dir, "origins")
        end = time.time() + 20
        while not os.path.exists(path) and time.time() < end:
            time.sleep(0.05)
        with open(path) as found:
            self.origins = json.load(found)

    def ask(self, path, origin="a", **headers):
        host, port = self.origins[origin].split("//")[1].split(":")
        # two names, since WebKit gives a page another process by its site, and a port is no part of that
        self.assertEqual(host, {"a": "127.0.0.1", "b": "localhost"}[origin])
        peer = socket.create_connection(("127.0.0.1", int(port)), 10)
        lines = ["GET %s HTTP/1.1" % path, "Host: x"] + ["%s: %s" % (name.replace("_", "-"), value) for name, value in headers.items()]
        if "Upgrade" not in headers:
            lines.append("Connection: close")
        peer.sendall(("\r\n".join(lines) + "\r\n\r\n").encode("ascii"))
        said = b""
        while True:
            more = peer.recv(65536)
            if not more:
                break
            said += more
        peer.close()
        head, _, body = said.partition(b"\r\n\r\n")
        first, _, rest = head.decode("ascii").partition("\r\n")
        return int(first.split()[1]), dict(line.split(": ", 1) for line in rest.split("\r\n")), body

    def test_a_page_and_the_headers_it_asks_for(self):
        self.assertNotEqual(self.origins["a"], self.origins["b"])
        for origin in ("a", "b"):
            status, headers, body = self.ask("/page.html", origin)
            self.assertEqual((status, body, headers["Content-Type"]), (200, b"<p>page", "text/html; charset=utf-8"))
            self.assertFalse(set(headers) & {"Content-Security-Policy", "Access-Control-Allow-Origin"})
        headers = self.ask("/page.html?csp=sandbox%20allow-scripts&charset=Shift_JIS&open=1")[1]
        self.assertEqual((headers["Content-Security-Policy"], headers["Content-Type"], headers["Access-Control-Allow-Origin"]),
                         ("sandbox allow-scripts", "text/html; charset=Shift_JIS", "*"))
        self.assertEqual(self.ask("/absent.html")[0], 404)
        self.assertEqual(self.ask("/../../../../etc/hosts")[0], 404)

    def test_auth_answers_who_asked(self):
        status, headers, _ = self.ask("/auth")
        self.assertEqual((status, headers["WWW-Authenticate"]), (401, 'Basic realm="stage2"'))
        given = base64.b64encode(b"a/persist:one:pw").decode("ascii")
        self.assertEqual(self.ask("/auth", Authorization="Basic " + given)[2], b"a/persist")

    def test_a_download_is_whole_and_takes_a_while(self):
        began = time.time()
        _, headers, body = self.ask("/download?bytes=100001")
        self.assertEqual((len(body), headers["Content-Length"]), (100001, "100001"))
        self.assertIn("attachment", headers["Content-Disposition"])
        self.assertGreater(time.time() - began, 0.5)

    def test_a_socket_says_hello(self):
        key = "dGhlIHNhbXBsZSBub25jZQ=="
        status, headers, body = self.ask("/ws", Upgrade="websocket", Connection="Upgrade", Sec_WebSocket_Key=key)
        self.assertEqual((status, headers["Sec-WebSocket-Accept"]), (101, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="))
        self.assertEqual(body, b"\x81\x05hello")


if __name__ == "__main__":
    unittest.main()
