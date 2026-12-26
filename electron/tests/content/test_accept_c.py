# platform: host-agnostic -- python3, and the accept_cli that tests/electron/accept-c.sh builds, named by ACCEPT_CLI
# spec: electron/content/contentlib.py, electron/content/defaultslib.py -- the reference that the C must agree with
import json
import os
import random
import subprocess
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [os.path.normpath(os.path.join(HERE, "..", "..", "content")), HERE]
import contentlib as c  # noqa: E402


class CLI:
    """The C program, one request at a time."""

    def __init__(self):
        self.p = subprocess.Popen([os.environ["ACCEPT_CLI"]], stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def __call__(self, op, **request):
        self.p.stdin.write(json.dumps(dict(request, op=op)).encode("ascii") + b"\n")
        self.p.stdin.flush()
        line = self.p.stdout.readline()
        if not line:
            raise AssertionError("accept_cli died, %s, at %s %r" % (self.p.wait(), op, repr(request)[:2000]))
        return json.loads(line.decode("utf-8"))

    def json(self, data, canonical=True):
        return self("json", hex=data.hex(), canonical=canonical)

    def close(self):
        self.p.stdin.close()
        self.p.stdout.close()
        if self.p.wait():
            raise AssertionError("accept_cli ended with %d" % self.p.returncode)


class JSON(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cli = CLI()
        cls.addClassCleanup(cls.cli.close)

    def agree(self, data):
        got = self.cli.json(data)
        try:
            c.loads_canonical(data)
        except c.ContentError as e:
            self.assertFalse(got["ok"], (data[:200], str(e)))
        else:
            self.assertTrue(got["ok"], (data[:200], got))
            self.assertEqual(got["text"].encode("utf-8"), data)

    def test_the_content(self):
        for n in c.FILES:
            with open(os.path.join(c.C0, n), "rb") as f:
                self.agree(f.read())

    def test_canonical_or_refused_as_the_reference_says(self):
        for data in (b"", b" ", b"1", b"-1", b"0", b"-0", b"01", b"1.0", b"1e2", b"+1", b"-", b"1 ", b" 1", b"1,", b"nul", b"null",
                     b"true", b"false", b"True", b"NaN", b"Infinity", b"9007199254740991", b"-9007199254740991",
                     b"9007199254740992", b"99999999999999999999999", b'""', b'"', b'"a', b'"\\"', b'"\\"\\\\"', b'"\\/"', b'"/"',
                     b'"\\n\\r\\t\\b\\f"', b'"\\u000a"', b'"\\u001f"', b'"\\u001F"', b'"\x1f"', b'"\x7f"', b'"\\u0041"', b'"\\x"',
                     b'"\\u12"', b'"\\u00e9"', b'"\xc3\xa9"', b'"\xc3"', b'"\xc0\x80"', b'"\xed\xa0\x80"', b'"\xf4\x90\x80\x80"',
                     b'"\xf0\x9f\x98\x80"', b'"\xf0\x80\x80\x80"', b'"\xe0\x80\x80"', b'"\xff"', b'"\\ud800"', b'"\\ud83d\\ude00"',
                     b'"\\ude00"', b'"\\ud83dx"', b'"\\ud83d\\u0041"', b"[]", b"[1,2]", b"[1, 2]", b"[1,]", b"[,1]", b"[1", b"[", b"]", b"[1}",
                     b"{}", b'{"a":1}', b'{"a":1,"b":2}', b'{"b":1,"a":2}', b'{"a":1,"a":1}', b'{"a":1,"b":0,"a":2}', b'{"a"}',
                     b'{"a":}', b'{a:1}', b'{"a":1,}', b'{"a" :1}', b"{1:2}", b'{"a":1}x', b"\xef\xbb\xbf{}", b"{}\n", b"{}\x00",
                     b'{"":1}', b'{"\xf0\x90\x80\x80":2,"\xee\x80\x80":1}', b'{"\xee\x80\x80":1,"\xf0\x90\x80\x80":2}',
                     b'{"\\n":1,"a":2}', b'{"a":{"b":[{"c":null}]}}'):
            self.agree(data)

    def test_random_values(self):
        r = random.Random(8785)

        def value(depth):
            k = r.randrange(9 if depth else 6)
            if k < 2:
                return r.choice([None, True, False])
            if k < 4:
                return r.choice([0, -1, 7, r.randrange(-2 ** 53 + 1, 2 ** 53)])
            if k < 6:
                return text()
            if k < 7:
                return [value(depth - 1) for _ in range(r.randrange(4))]
            return {text(): value(depth - 1) for _ in range(r.randrange(6))}

        def text():
            return "".join(chr(r.choice([r.randrange(1, 0x80), r.randrange(0x80, 0x900), r.randrange(0xe000, 0x10000),
                                         r.randrange(0x10000, 0x110000)])) for _ in range(r.randrange(5)))
        for _ in range(3000):
            data = c.canonical(value(4))
            self.agree(data)
            broken = bytearray(data)
            broken[r.randrange(len(data))] = r.choice(b'\x00\x1f "\\,:[]{}019aun\x80\xc3\xed\xf0\xff')
            # spec: EHJSON.h -- a NUL is the one thing this reader refuses and the reference takes
            if b"\\u0000" not in broken:
                self.agree(bytes(broken))

    def test_any_form_is_read_when_it_need_not_be_canonical(self):
        for data, want in ((b' { "b" : 1 , "a" : [ 1.25 , -2.5e+3, 0.1 ] } ', '{"a":[1.25,-2.5e+3,0.1],"b":1}'),
                           (b'"\\ud83d\\ude00\\/\\u0041"', '"\U0001f600/A"'), (b"-0", "-0"), (b"9007199254740992", "9007199254740992")):
            self.assertEqual(self.cli.json(data, False), {"ok": True, "text": want})
        for data in (b'{"a":1,"b":2,"a":1}', b'"\\ud800"', b'"\xff"', b"01", b"1.", b".5", b"1e", b"NaN", b"[1 2]", b"1 1", b""):
            self.assertFalse(self.cli.json(data, False)["ok"], data)

    def test_its_own_bounds(self):
        for canonical in (True, False):
            for data, why in ((b"[" * 64 + b"]" * 64, None), (b"[" * 65 + b"]" * 65, "deep"), (b"[" * 1000 + b"]" * 1000, "deep"),
                              (b'{"a":' * 100000, "deep"), (b'"\\u0000"', "NUL"), (b'{"a\\u0000":1}', "NUL"),
                              (b"[" + b"0," * (1 << 20) + b"0]", "values")):
                got = self.cli.json(data, canonical)
                self.assertEqual(got["ok"], why is None, data[:20])
                if why:
                    self.assertIn(why, got["why"])

    def test_a_reason_names_the_key_and_is_one_clean_line(self):
        self.assertIn('"twice"', self.cli.json(b'{"twice":1,"twice":2}')["why"])
        got = self.cli.json(('{"' + "\\n" + "\u00e9" * 300 + '":1,"' + "\\n" + "\u00e9" * 300 + '":2}').encode("utf-8"))["why"]
        self.assertNotIn("\n", got)
        self.assertLess(len(got.encode("utf-8")), 200)


if __name__ == "__main__":
    unittest.main()
