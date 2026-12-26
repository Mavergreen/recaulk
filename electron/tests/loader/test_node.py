# platform: host-agnostic -- python3 and its standard library; what it runs is for 10.9
# spec: electron/runtime/loader/EHNodeFacts.h -- what the loader reads of an installed Node before any of it is loaded, from
#       prefixes made up here. PROGRAMS has node_cli and the libraries that tests/electron/loader.sh made
import json
import os
import plistlib
import random
import shutil
import struct
import subprocess
import tempfile
import unittest

PROGRAMS = os.environ["PROGRAMS"]
EMBEDDING = {
    "schema": 1, "release": "24.24.0-mavericks.15", "node_version": "24.24.0", "module_version": 137, "napi_version": 10,
    "arch": "x86_64", "min_macos": "10.9", "dylib": "lib/libnode.137.dylib", "install_name": "@rpath/libnode.137.dylib",
    "startup_snapshot": "lib/node/startup.blob", "headers": "include/node",
    "cxx_runtime": {"product": "libcxx22", "min_version": "22.1.8-mavericks.50"}, "defines": ["A"], "cxxflags": ["-std=c++20"]}


class Case(unittest.TestCase):
    def setUp(self):
        self.root = os.path.realpath(tempfile.mkdtemp(prefix="nd."))
        self.addCleanup(shutil.rmtree, self.root)

    def cli(self, *args, **env):
        r = subprocess.run([os.path.join(PROGRAMS, "node_cli")] + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           env=dict({"PATH": "/usr/bin:/bin"}, **env), timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr.decode("utf-8", "replace")[-500:])
        return r.stdout.decode("utf-8").splitlines()


class Installed(Case):
    def setUp(self):
        Case.setUp(self)
        self.node, self.cxx = os.path.join(self.root, "node24"), os.path.join(self.root, "libcxx22")
        self.libnode = os.path.join(self.node, "lib", "libnode.137.dylib")
        self.libcxx = os.path.join(self.cxx, "lib", "libc++.1.dylib")
        self.json = os.path.join(self.node, "share", "node", "embedding.json")
        for f in (self.libnode, self.libcxx, self.json):
            os.makedirs(os.path.dirname(f))
        self.library("libnode.dylib")
        shutil.copy(os.path.join(PROGRAMS, "libcxx.dylib"), self.libcxx)
        self.write(EMBEDDING)
        self.plist(self.cxx, product="libcxx22", version="22.1.8-mavericks.51")

    def library(self, name):
        shutil.copy(os.path.join(PROGRAMS, name), self.libnode)

    def write(self, value):
        with open(self.json, "w") as f:
            f.write(value if isinstance(value, str) else json.dumps(value))

    def plist(self, prefix, **keys):
        with open(os.path.join(prefix, "mavergreen.plist"), "wb") as f:
            plistlib.dump(keys, f)

    def read(self, prefix=None):
        keys = ("whole", "why", "length", "product", "version", "libnode", "node", "numbers")
        return dict(zip(keys, self.cli("installed", prefix or self.node)))

    def lacks(self, why, embedding=True, **wants):
        """What can't be read is empty, for the rule installed to refuse, and WHY says it."""
        x = self.read()
        self.assertEqual((x["whole"], x["product"], x["version"]), ("0", "", ""), x)
        self.assertIn(why, x["why"])
        self.assertEqual(int(x["length"]) > 0, embedding, x)
        for k, v in wants.items():
            self.assertEqual(x[k], v)

    def test_whole(self):
        want = {"whole": "1", "why": "", "length": str(os.path.getsize(self.json)), "product": "libcxx22", "version": "22.1.8-mavericks.51",
                "libnode": self.libnode, "node": "24.24.0", "numbers": "137 10"}
        self.assertEqual(self.read(), want)
        os.symlink(self.node, os.path.join(self.root, "link"))
        self.assertEqual(self.read(os.path.join(self.root, "link")), want)

    def test_it_judges_no_release_and_passes_over_what_it_does_not_know(self):
        # spec: electron/content/schemas/requirements-schema.json, rule installed -- node24 may add keys, and EHLaunchInstalled judges
        self.write(dict(EMBEDDING, module_version=147, napi_version=11, release="26.1.0-mavericks.2", node_version="26.1.0", arch="arm64",
                        extra={"deep": [1, {"a": None}]}, cxx_runtime=dict(EMBEDDING["cxx_runtime"], abi=2)))
        x = self.read()
        self.assertEqual((x["whole"], x["node"], x["numbers"]), ("1", "26.1.0", "147 11"))

    def test_an_embedding_json_that_is_no_use(self):
        for value, why in (("", "embedding.json"), ("[]", "schema"), ("{", "embedding.json"), (json.dumps(EMBEDDING) + "{}", "embedding.json"),
                           (dict(EMBEDDING, schema=2), "schema"), (dict(EMBEDDING, dylib=7), "dylib"),
                           (dict(EMBEDDING, module_version="137"), "module_version"), (dict(EMBEDDING, dylib="../out/libnode.137.dylib"), "leaves the prefix"),
                           (dict(EMBEDDING, dylib="/etc/hosts"), "leaves the prefix"), (dict(EMBEDDING, dylib="lib/none"), "No such file")):
            with self.subTest(value):
                self.write(value)
                self.lacks(why, embedding=value != "")
        for f, why in ((lambda: os.mkfifo(self.json), "not a regular file"), (lambda: os.mkdir(self.json), "not a regular file"), (lambda: None, "No such file"),
                       (lambda: os.symlink("/etc/hosts", self.json), "leaves the prefix")):
            if os.path.isdir(self.json):
                os.rmdir(self.json)
            elif os.path.lexists(self.json):
                os.remove(self.json)
            f()
            self.lacks(why, embedding=False)

    def test_the_library_that_libnode_leads_to(self):
        # the first of its rpaths has none, and the second has a link to another prefix: the real one counts
        self.library("libnode-two-rpaths.dylib")
        self.assertEqual(self.read()["version"], "22.1.8-mavericks.51")
        # platform: dyld goes on to the next rpath from a file that it can't load
        os.mkdir(os.path.join(self.node, "lib", "none"))
        with open(os.path.join(self.node, "lib", "none", "libc++.1.dylib"), "w") as f:
            f.write("text")
        self.assertEqual(self.read()["version"], "22.1.8-mavericks.51")
        other = os.path.join(self.root, "other")
        shutil.copytree(self.cxx, other)
        self.plist(other, product="libcxx23", version="23.0.0-mavericks.1")
        os.remove(self.libcxx)
        os.symlink(os.path.join(other, "lib", "libc++.1.dylib"), self.libcxx)
        self.assertEqual((self.read()["product"], self.read()["version"]), ("libcxx23", "23.0.0-mavericks.1"))

    def test_a_library_that_cannot_be_told(self):
        for name, why in (("libnode-alone.dylib", "loads no libc++"), ("libcxx.dylib", "loads no libc++"),
                          ("libnode-two.dylib", "loads 2 libc++ libraries")):
            self.library(name)
            self.lacks(why, libnode=self.libnode)
        self.library("libnode.dylib")
        plist = os.path.join(self.cxx, "mavergreen.plist")
        for keys in ({}, {"product": "libcxx22"}, {"version": "1"}, {"product": 1, "version": "1"}, {"product": "", "version": "1"}, {"product": "libcxx22", "version": ""}, {"product": "x" * 64, "version": "1"}):
            self.plist(self.cxx, **keys)
            self.lacks("names no product and version")
        with open(plist, "w") as f:
            f.write("not a plist")
        self.lacks("names no product and version")
        os.remove(plist)
        self.lacks("in no Mavergreen product")
        os.mkfifo(plist)
        self.lacks("not a regular file")
        os.remove(self.libcxx)
        self.lacks("which its rpaths don't find")

    def test_a_libnode_that_is_no_library(self):
        for data in (b"", b"text", b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe" + b"\xff" * 40):
            with open(self.libnode, "wb") as f:
                f.write(data)
            self.lacks("no x86_64 image")


class Images(Case):
    def loads(self, *data):
        names = []
        for i, d in enumerate(data):
            names.append(os.path.join(self.root, str(i)))
            with open(names[-1], "wb") as f:
                f.write(d)
        env = {"DYLD_INSERT_LIBRARIES": "/usr/lib/libgmalloc.dylib", "MALLOC_STRICT_SIZE": "1"}
        return [x for x in self.cli("loads", *names, **env) if x[:1] in ("0", "1")]

    def setUp(self):
        Case.setUp(self)
        with open(os.path.join(PROGRAMS, "libnode.dylib"), "rb") as f:
            self.thin = f.read()
        self.want = "1 @rpath/libc++.1.dylib /usr/lib/libSystem.B.dylib"

    def fat(self, *slices):
        out, at, body = struct.pack(">II", 0xCAFEBABE, len(slices)), 4096, b""
        for cpu, data in slices:
            out += struct.pack(">IIIII", cpu, 3, at + len(body), len(data), 12)
            body += data + b"\0" * (-len(data) % 4096)
        return out.ljust(4096, b"\0") + body

    def test_thin_and_fat(self):
        arm, intel = 0x0100000C, 0x01000007
        said = self.loads(self.thin, self.fat((arm, b"junk"), (intel, self.thin)), self.fat((arm, self.thin)), self.fat((intel, b"junk")),
                          self.fat((intel, self.thin))[:4200])
        self.assertEqual(said[:2], [self.want] * 2)
        said += self.loads(self.thin[:4] + struct.pack("<I", arm) + self.thin[8:])
        for x in said[2:]:
            self.assertTrue(x.startswith("0 ") and x.endswith("has no x86_64 image that can be read"), x)

    def test_a_name_without_an_end(self):
        def image(name):
            return struct.pack("<IIIIIIII", 0xFEEDFACF, 0x01000007, 3, 6, 1, 24 + len(name), 0, 0) + struct.pack("<IIIIII", 12, 24 + len(name), 24, 0, 0, 0) + name
        said = self.loads(image(b"/a.dylib"), image(b"/b.dyli\0"))
        self.assertTrue(said[0].startswith("0 "), said)
        self.assertEqual(said[1], "1 /b.dyli")
        # and a command without a size, which would never be passed
        none = struct.pack("<IIIIIIIIII", 0xFEEDFACF, 0x01000007, 3, 6, 1, 8, 0, 0, 0x99, 0)
        self.assertTrue(self.loads(none)[0].startswith("0 "))

    def test_damage(self):
        """It reads nothing past what it has, whatever the file says: Guard Malloc puts each block at the end of a page."""
        commands = 32 + struct.unpack_from("<I", self.thin, 20)[0]
        rng, seen = random.Random(5), {"0": 0, "1": 0}
        cases = [self.thin[:n] for n in range(0, commands + 9, 7)]
        for _ in range(3000):
            b = bytearray(self.thin[:commands + 64])
            for _ in range(rng.choice((1, 1, 2, 4))):
                at = rng.randrange(16, commands) & ~3
                struct.pack_into("<I", b, at, rng.choice((0, 1, 7, 8, 12, 16, 23, 24, 0xFFFFFFFF, 0x7FFFFFFF, 0x80000000, rng.randrange(256))))
            cases.append(bytes(b))
        for i in range(0, len(cases), 500):
            for x in self.loads(*cases[i:i + 500]):
                seen[x[0]] += 1
        self.assertEqual(sum(seen.values()), len(cases))
        self.assertTrue(min(seen.values()) > 100, seen)


if __name__ == "__main__":
    unittest.main()
