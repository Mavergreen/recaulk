# platform: host-agnostic -- python3 and its standard library; what it runs is for 10.9
# spec: electron/runtime/loader/EHAddon.h -- the main script and the addons of made-up bundles. PROGRAMS has addon_cli and the
#       libraries that tests/electron/addon.sh made
import copy
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [os.path.join(HERE, "..", "content")]
import receipts  # noqa: E402
import test_c_names  # noqa: E402

PROGRAMS = os.environ["PROGRAMS"]
RES = receipts.RES
SYSTEM = {"product": "system"}


class Bundle(unittest.TestCase):
    def setUp(self):
        self.root = os.path.realpath(tempfile.mkdtemp(prefix="ad."))
        self.addCleanup(shutil.rmtree, self.root)
        self.contents = os.path.join(self.root, "A.app", "Contents")
        self.resources = os.path.join(self.contents, "Resources")
        self.receipt = copy.deepcopy(receipts.SAMPLE)
        self.receipt.update(findings=[])
        self.receipt["requirements"]["node"] = []
        self.receipt["files"]["load_before"] = []
        self.outputs = {f["path"]: f for f in self.receipt["files"]["outputs"] if "node_modules" not in f["path"] and f["state"] != "linked"}
        self.write("app.asar/main.js", "right")

    def write(self, name, text):
        path = os.path.join(self.resources, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(text)
        return path

    def output(self, name, text="x"):
        self.outputs[RES + name] = dict(self.outputs[receipts.MAIN], path=RES + name)
        return self.write(name, text)

    def link(self, name, target):
        self.outputs[RES + name] = {"path": RES + name, "state": "linked", "target": target}
        os.symlink(target, os.path.join(self.resources, name))

    def library(self, name, program):
        path = self.output(name)
        shutil.copy(os.path.join(PROGRAMS, program), path)
        return path

    def addon(self, name, program, cxx=None, before=()):
        item = {"path": RES + name, "napi": 8}
        if cxx:
            item["cxx_runtime"] = cxx
        self.receipt["requirements"]["node"].append(item)
        if before:
            self.receipt["files"]["load_before"].append({"addon": RES + name, "images": [RES + n for n in before]})
        return self.library(name, program)

    def cli(self, *args, **more):
        r = self.receipt
        r["files"]["outputs"] = [self.outputs[n] for n in sorted(self.outputs)]
        r["requirements"]["node"].sort(key=lambda x: x["path"])
        got = subprocess.run([os.path.join(PROGRAMS, "addon_cli"), more.get("resources", self.resources)] + list(args),
                             input=receipts.packed(r)[0], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=60,
                             env={"PATH": "/usr/bin:/bin"})
        self.assertEqual(got.returncode, 0, got.stderr.decode("utf-8", "replace")[-500:])
        return got.stdout.decode("utf-8").splitlines()

    def opens(self, *paths):
        self.assertEqual(self.cli("open", *paths), ["opened"] * len(paths))

    def refuses(self, path, *said):
        got, = self.cli("open", path)
        self.assertTrue(got.startswith("refused "), got)
        for s in said:
            self.assertIn(s, got)


class Names(unittest.TestCase):
    def test_every_field_is_in_the_schema(self):
        text = test_c_names.read("runtime", "loader", "EHAddon.c")
        self.assertIn("F(files, ", text)
        self.assertEqual(test_c_names.strange(text), [])


class Entry(Bundle):
    def test_an_app_that_was_shipped_with_two_archives(self):
        """`app` is the other archive, and Electron would start the app from there"""
        self.receipt["entry"] = {"payload": "app.asar", "main": "main.js"}
        self.output("app-x64.asar/main.js", "wrong")
        self.output("app-x64.asar/package.json", '{"main": "main.js"}')
        preload = self.output("app-x64.asar/dist/p.js")
        self.link("app", "app-x64.asar")
        self.link("app.asar.unpacked", "app.asar")
        window = [x for x in self.receipt["configurations"]["creations"] if x["kind"] == "browser-window"][0]
        window["values"]["preload"] = {"provenance": "explicit", "value": "app/dist/p.js"}
        payload = os.path.join(self.resources, "app.asar")
        self.assertEqual(self.cli("entry"), ["1", "", payload, os.path.join(payload, "main.js"), "right"])
        through = os.path.join(self.resources, "app", "dist", "p.js")
        self.assertEqual(self.cli("payload", preload, through), ["app/dist/p.js"] * 2)
        self.assertEqual(self.cli("payload", os.path.join(self.resources, "app.asar.unpacked", "main.js")), ["app.asar/main.js"])
        # an addon that is reached by the link is the one in the receipt
        self.addon("app.asar/a.node", "plain.dylib")
        self.opens(os.path.join(self.resources, "app.asar.unpacked", "a.node"))

    def test_a_script_in_a_directory(self):
        self.receipt["entry"] = {"payload": "app", "main": "lib/start.js"}
        self.output("app/lib/start.js", "right")
        self.output("app/package.json", '{"main": "other.js"}')
        self.output("app/other.js", "wrong")
        payload = os.path.join(self.resources, "app")
        self.assertEqual(self.cli("entry"), ["1", "", payload, os.path.join(payload, "lib/start.js"), "right"])

    def test_a_script_that_is_gone_or_leads_elsewhere(self):
        main = os.path.join(self.resources, "app.asar", "main.js")
        for name in ("app.asar/other.js", "app/main.js"):
            other = self.write(name, "wrong")
            os.remove(main)
            self.assertEqual(self.cli("entry")[0], "0")
            os.symlink(other, main)
            got = self.cli("entry")
            self.assertEqual(got[0], "0")
            self.assertIn("app.asar/main.js", got[1])
        shutil.rmtree(os.path.dirname(main))
        os.symlink("app", os.path.dirname(main))
        self.assertEqual(self.cli("entry")[0], "0")


class Addon(Bundle):
    def test_an_image_to_load_before(self):
        a = self.addon("app.asar/a.node", "flat.dylib", before=["app.asar/shim.dylib"])
        shim = self.library("app.asar/shim.dylib", "shim.dylib")
        self.assertIn("EHTestNode", self.cli("bare", a)[0])
        self.opens(a, a)
        # the disk's letter case and the caller's may differ
        if os.path.exists(a.upper()):
            self.opens(os.path.join(self.resources, "APP.asar", "A.node"))
        with open(shim, "wb") as f:
            f.write(b"text")
        self.refuses(a, "shim.dylib")
        os.remove(shim)
        self.refuses(a, "shim.dylib")
        os.symlink(os.path.join(PROGRAMS, "shim.dylib"), shim)
        self.refuses(a, "shim.dylib")
        os.remove(shim)
        shutil.copy(os.path.join(PROGRAMS, "shim.dylib"), os.path.join(self.resources, "app.asar", "b.dylib"))
        os.symlink("b.dylib", shim)
        self.refuses(a, "shim.dylib")

    def test_images_in_order_and_of_that_addon_alone(self):
        a = self.addon("app.asar/a.node", "flat.dylib", before=["app.asar/one.dylib", "app.asar/shim.dylib"])
        b = self.addon("app.asar/b.node", "flat.dylib")
        self.library("app.asar/one.dylib", "plain.dylib")
        self.library("app.asar/shim.dylib", "shim.dylib")
        got = self.cli("open", b, a, b)
        self.assertIn("EHTestNode", got[0])
        self.assertEqual(got[1:], ["opened"] * 2)

    def test_a_name_with_an_accent(self):
        a = self.addon("app.asar/\u00e9/a.node", "flat.dylib", before=["app.asar/\u00e9/shim.dylib"])
        self.library("app.asar/\u00e9/shim.dylib", "shim.dylib")
        self.opens(a)

    def test_an_addon_that_no_receipt_speaks_of(self):
        a = self.addon("app.asar/a.node", "plain.dylib")
        self.opens(a)
        inside = os.path.join(self.resources, "app.asar", "b.node")
        outside = os.path.join(self.root, "b.node")
        for to in (inside, outside):
            shutil.copy(a, to)
            self.refuses(to, to, "receipt")
        # by a link, it is the file that counts
        os.remove(inside)
        os.symlink("a.node", inside)
        self.opens(inside)
        os.remove(inside)
        os.symlink(outside, inside)
        self.refuses(inside, "receipt")
        for path in ("app.asar/a.node", "", os.path.join(self.resources, "none.node"), self.resources):
            self.refuses(path, "receipt")

    def test_a_cxx_library_that_the_receipt_does_not_have(self):
        for i, program in enumerate(("on-cxx.dylib", "on-cxxabi.dylib", "on-stdcxx.dylib")):
            self.opens(self.addon("app.asar/s%d.node" % i, program, SYSTEM))
            self.refuses(self.addon("app.asar/u%d.node" % i, program), "/usr/lib/lib", "cxx_runtime")

    def test_a_cxx_library_behind_libraries_of_the_payload(self):
        # through.dylib loads middle by its own rpath, and middle loads last by @rpath with none of its own
        for name in ("middle", "last"):
            self.library("app.asar/lib/%s.dylib" % name, name + ".dylib")
        self.refuses(self.addon("app.asar/a.node", "through.dylib"), "/usr/lib/libc++.1.dylib", "last.dylib")
        self.opens(self.addon("app.asar/b.node", "through.dylib", SYSTEM))
        self.library("app.asar/lib/last.dylib", "last-plain.dylib")
        self.opens(os.path.join(self.resources, "app.asar", "a.node"))

    def test_libraries_that_load_each_other(self):
        self.library("app.asar/lib/ping.dylib", "ping.dylib")
        self.library("app.asar/lib/pong.dylib", "pong.dylib")
        self.opens(self.addon("app.asar/a.node", "on-ping.dylib"))

    def test_an_addon_that_cannot_be_read(self):
        a = self.addon("app.asar/a.node", "plain.dylib")
        with open(a, "wb") as f:
            f.write(b"text")
        self.refuses(a, "x86_64")

    def test_a_library_of_the_system_may_have_its_own(self):
        """/usr/lib/libobjc.A.dylib loads libc++abi, and isn't the bundle's"""
        self.opens(self.addon("app.asar/a.node", "on-objc.dylib"))


if __name__ == "__main__":
    unittest.main()
