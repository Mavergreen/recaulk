# platform: host-agnostic -- python3 and its standard library; what it runs is for 10.9
# spec: electron/runtime/loader/EHAddon.h -- the main script and the addons of made-up bundles. PROGRAMS has addon_cli and the
#       libraries that tests/electron/addon.sh made
import copy
import os
import shutil
import struct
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
ARM = 0x0100000C


def patched(program, at, word):
    with open(os.path.join(PROGRAMS, program), "rb") as f:
        data = bytearray(f.read())
    struct.pack_into("<I", data, at, word)
    return bytes(data)


def loading_as(program, command, name=b"/usr/lib/libc++.1.dylib"):
    """PROGRAM, with the load command that has NAME turned into another"""
    with open(os.path.join(PROGRAMS, program), "rb") as f:
        data = f.read()
    at = data.index(name) - 24      # the size of a dylib_command
    assert struct.unpack_from("<I", data, at)[0] == 0xC
    return patched(program, at, command)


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
        got = subprocess.run([more.get("program", os.path.join(PROGRAMS, "addon_cli")), more.get("resources", self.resources)] + list(args),
                             input=receipts.packed(r)[0], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=60,
                             env=dict({"PATH": "/usr/bin:/bin"}, **more.get("env", {})))
        self.assertEqual(got.returncode, 0, got.stderr.decode("utf-8", "replace")[-500:])
        return got.stdout.decode("utf-8").splitlines()

    def opens(self, *paths):
        self.assertEqual(self.cli("open", *paths), ["opened"] * len(paths))

    def fails(self, path, *said, **more):
        """Node's own dlopen says why, and nothing is observed"""
        got, = self.cli("open", path, **more)
        self.assertTrue(got.startswith("failed dlopen("), got)
        for s in said:
            self.assertIn(s, got)

    def refuses(self, path, *said, **more):
        got, = self.cli("open", path, **more)
        word = "cxx-runtime" if "libc++" in got or "libstdc++" in got else "addon"
        self.assertTrue(got.startswith("refused %s: " % word), got)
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
        os.remove(main)
        os.mkdir(main)
        self.assertEqual(self.cli("entry")[0], "0")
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
        for path in ("app.asar/a.node", "./a.node", "a.node", ""):
            self.refuses(path, "absolute")

    def put(self, name, data):
        path = os.path.join(self.resources, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f:
            f.write(data)
        return path

    def test_an_app_that_tries_its_arm64_addon_first(self):
        """spec: receipt-schema.json, requirements.node -- an addon for another processor is only an output"""
        self.output("app.asar/arm64/a.node")
        arm = self.put("app.asar/arm64/a.node", patched("plain.dylib", 4, ARM))
        self.assertEqual([x.split(" ")[0] for x in self.cli("open", arm, self.addon("app.asar/x64/a.node", "plain.dylib"))], ["failed", "opened"])
        self.fails(arm, "wrong architecture")

    def test_a_path_that_node_cannot_open_either(self):
        a = self.addon("app.asar/a.node", "plain.dylib", SYSTEM)
        with open(a, "rb") as f:
            good = f.read()
        fat = struct.pack(">IIIIIII", 0xCAFEBABE, 1, ARM, 0, 4096, len(good), 12).ljust(4096, b"\0") + good
        for place in ("app.asar/b.node", "app.asar/a.node", "../../../b.node"):
            for data in (b"", b"text", b"x" * 5000, patched("plain.dylib", 4, ARM), fat):
                self.fails(self.put(place, data), "no suitable image found")
            os.remove(os.path.join(self.resources, place))
            self.fails(os.path.join(self.resources, place), "image not found")
        self.fails(os.path.join(a, "b.node"), "image not found")
        self.fails(self.resources, "not a file")

    def test_what_may_not_pass_for_a_file_that_node_cannot_open(self):
        with open(os.path.join(PROGRAMS, "plain.dylib"), "rb") as f:
            good = f.read()
        intel = 0x01000007

        def fat(*slices):
            return b"".join([struct.pack(">II", 0xCAFEBABE, len(slices))] + [struct.pack(">IIIII", c, 3, 4096, len(good), 12) for c in slices]).ljust(
                4096, b"\0") + good
        for data in (good, good[:3000], good[:40], fat(ARM, intel), fat(intel), fat(*[ARM] * 40 + [intel]), fat(intel)[:4096]):
            self.refuses(self.put("app.asar/b.node", data), "receipt")
        b = os.path.join(self.resources, "app.asar", "b.node")
        os.chmod(b, 0)
        self.refuses(b, "receipt")
        os.remove(b)
        os.mkfifo(b)
        self.refuses(b, "receipt")
        os.remove(b)
        # platform: dyld takes DYLD_LIBRARY_PATH's file of that name before the one it was given
        other = os.path.join(self.root, "other")
        os.mkdir(other)
        shutil.copy(os.path.join(PROGRAMS, "plain.dylib"), os.path.join(other, "b.node"))
        there = {"DYLD_LIBRARY_PATH": other}
        self.refuses(b, "another file", env=there)
        self.refuses(self.put("app.asar/b.node", patched("plain.dylib", 4, ARM)), "another file", env=there)
        self.fails(b, env={"DYLD_FALLBACK_LIBRARY_PATH": other})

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
        a = os.path.join(self.resources, "app.asar", "a.node")
        self.opens(a)
        # dyld goes on to the next rpath, and so does the check
        first = os.path.join(self.resources, "app.asar", "none", "middle.dylib")
        os.makedirs(first)
        self.opens(a)
        os.rmdir(first)
        os.mkfifo(first)
        self.assertEqual(len(self.cli("ask", a)), 1)
        os.remove(first)
        with open(os.path.join(PROGRAMS, "middle.dylib"), "rb") as f:
            middle = f.read()
        for data in (b"text", patched("middle.dylib", 4, ARM), middle[:3000]):
            self.put("app.asar/none/middle.dylib", data)
            self.opens(a)
        # the whole of the load commands of one that dyld passes over, and then one that isn't clean
        size = 32 + struct.unpack_from("<I", middle, 20)[0]
        self.put("app.asar/none/middle.dylib", middle[:size])
        self.opens(a)
        self.put("app.asar/lib/middle.dylib", patched("on-cxx.dylib", 0, 0xFEEDFACF))
        self.refuses(a, "/usr/lib/libc++.1.dylib")

    def test_a_library_that_dyld_cannot_load(self):
        """If the addon needs it, dyld says so to Node. If not, the addon opens without it."""
        self.put("app.asar/lib/ping.dylib", b"text")
        self.output("app.asar/lib/ping.dylib", "text")
        a = self.addon("app.asar/a.node", "on-ping.dylib")
        self.fails(a, "Library not loaded: @rpath/ping.dylib")
        self.put("app.asar/a.node", loading_as("on-ping.dylib", 0x80000018, b"@rpath/ping.dylib"))
        self.opens(a)

    def test_every_way_to_load_a_library(self):
        a = self.addon("app.asar/a.node", "on-cxx.dylib")
        for command in (0xC, 0x80000018, 0x8000001F, 0x80000023, 0x20):    # plain, weak, re-exported, upward, lazy
            self.put("app.asar/a.node", loading_as("on-cxx.dylib", command))
            self.refuses(a, "/usr/lib/libc++.1.dylib")

    def test_a_library_beside_the_executable(self):
        self.library("app.asar/lib/last.dylib", "last.dylib")
        program = os.path.join(self.contents, "MacOS", "Sample")
        os.makedirs(os.path.dirname(program))
        shutil.copy(os.path.join(PROGRAMS, "addon_cli"), program)
        self.refuses(self.addon("app.asar/a.node", "on-executable.dylib"), "last.dylib loads /usr/lib/libc++.1.dylib", program=program)

    def test_a_program_that_was_started_by_a_link(self):
        """platform: dyld does with @executable_path as with @loader_path: by the link first in a name, and never in an rpath
        (measured on 10.9.5)"""
        program, link = (os.path.join(self.root, *p) for p in (("A.app", "Contents", "MacOS", "Sample"), ("by", "MacOS", "Sample")))
        for p in (program, link):
            os.makedirs(os.path.dirname(p))
        shutil.copy(os.path.join(PROGRAMS, "addon_cli"), program)
        os.symlink(program, link)
        addons = [self.addon("app.asar/a%d.node" % i, p) for i, p in enumerate(("on-executable.dylib", "on-executable-rpath.dylib"))]
        for start in (program, link):
            for a in addons:
                with self.subTest(start=start, addon=a):
                    self.fails(a, "Library not loaded", program=start)
                    self.library("app.asar/lib/last.dylib", "last.dylib")
                    self.refuses(a, "last.dylib loads /usr/lib/libc++.1.dylib", program=start)
                    self.library("app.asar/lib/last.dylib", "last-plain.dylib")
                    self.assertEqual(self.cli("open", a, program=start), ["opened"])
                    os.remove(os.path.join(self.resources, "app.asar", "lib", "last.dylib"))

    def test_each_library_is_the_one_that_dyld_takes(self):
        """By a name or an rpath, with the addon and the program each opened as it is or by a link, and the library beside
        the file, the link, both or neither"""
        def at(*names):
            path = os.path.join(self.root, *names)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            return path
        shutil.copy(os.path.join(PROGRAMS, "addon_cli"), at("executable", "file", "MacOS", "p"))
        os.symlink(at("executable", "file", "MacOS", "p"), at("executable", "link", "MacOS", "p"))
        os.makedirs(at("loader", "file", "l", "none"))
        seen = 0
        for form in ("name", "rpath"):
            for by in ("loader", "executable"):
                name = "%s-%s.dylib" % (form, by)
                shutil.copy(os.path.join(PROGRAMS, name), at("loader", "file", "l", name))
                os.symlink(at("loader", "file", "l", name), at("loader", "link", "l", name))
                for places in ((), ("file",), ("link",), ("file", "link")):
                    last = [at(by, x, "x", "last.dylib") for x in places]
                    for f in last:
                        shutil.copy(os.path.join(PROGRAMS, "last-plain.dylib"), f)
                    for addon in ("file", "link"):
                        for program in ("file", "link"):
                            ways = [addon if by == "loader" else program, "file"][form == "rpath":]     # in dyld's order
                            want = [at(by, x, "x", "last.dylib") for x in ways if x in places] + ["none"]
                            with self.subTest(form=form, by=by, places=places, addon=addon, program=program):
                                self.assertEqual(self.cli("compare", at("loader", addon, "l", name), program=at("executable", program, "MacOS", "p")),
                                                 [want[0]] * 2)
                                seen += 1
                    for f in last:
                        os.remove(f)
        self.assertEqual(seen, 64)      # with the 16 that have it in neither place

    def test_one_library_by_two_paths(self):
        """platform: dyld loads a file once, and looks for what it loads beside the path that came first (measured on 10.9.5)"""
        a = self.addon("app.asar/a.node", "on-both.dylib")
        self.library("app.asar/x/l.dylib", "on-loader.dylib")
        os.makedirs(os.path.join(self.resources, "app.asar", "y"))
        self.link("app.asar/y/l.dylib", "../x/l.dylib")
        where = [os.path.join("app.asar", d, "lib", "last.dylib") for d in "xy"]
        self.library(where[0], "last-plain.dylib")
        self.library(where[1], "last.dylib")
        self.assertEqual(self.cli("compare", a), ["it loads none", os.path.join(self.resources, where[0])])
        self.opens(a)

    def test_a_damaged_addon(self):
        """No C++ library is why"""
        a = self.addon("app.asar/a.node", "plain.dylib")
        with open(a, "rb") as f:
            whole = f.read()
        self.put("app.asar/a.node", whole[:300])
        self.refuses(a, "refused addon: ", "no x86_64 image that can be read")
        self.put("app.asar/a.node", whole)
        os.chmod(a, 0)
        self.refuses(a, "refused addon: ", "no x86_64 image that can be read")

    def test_a_library_beside_a_link_to_the_addon(self):
        """platform: dyld takes a @loader_path that isn't an rpath's from the path it opened, and then from the real one
        (measured on 10.9.5)"""
        real = self.addon("app.asar/a.node", "on-loader.dylib")
        self.library("app.asar/lib/last.dylib", "last-plain.dylib")
        self.library("app.asar/by/lib/last.dylib", "last.dylib")
        self.link("app.asar/by/b.node", "../a.node")
        link = os.path.join(self.resources, "app.asar", "by", "b.node")
        self.opens(real)
        self.refuses(link, "by/lib/last.dylib loads /usr/lib/libc++.1.dylib")
        self.put("app.asar/by/lib/last.dylib", b"text")
        self.opens(link)
        self.put("app.asar/lib/last.dylib", b"text")
        self.library("app.asar/by/lib/last.dylib", "last-plain.dylib")
        self.opens(link)
        os.remove(os.path.join(self.resources, "app.asar", "by", "lib", "last.dylib"))
        del self.outputs[RES + "app.asar/by/lib/last.dylib"]
        self.library("app.asar/lib/last.dylib", "last.dylib")
        self.refuses(link, "last.dylib loads /usr/lib/libc++.1.dylib")

    def test_a_link_in_a_circle(self):
        for name, to in (("b.node", "c.node"), ("c.node", "b.node")):
            os.symlink(to, os.path.join(self.resources, "app.asar", name))
        self.fails(os.path.join(self.resources, "app.asar", "b.node"))

    def test_libraries_that_load_each_other(self):
        self.library("app.asar/lib/ping.dylib", "ping.dylib")
        self.library("app.asar/lib/pong.dylib", "pong.dylib")
        self.opens(self.addon("app.asar/a.node", "on-ping.dylib"))

    def test_images_outside_resources(self):
        a = self.addon("app.asar/a.node", "flat.dylib", before=["shim.dylib"])
        name = "Contents/Frameworks/shim.dylib"
        self.receipt["files"]["load_before"][0]["images"] = [name]
        self.outputs[name] = dict(self.outputs[receipts.MAIN], path=name)
        os.mkdir(os.path.join(self.contents, "Frameworks"))
        shutil.copy(os.path.join(PROGRAMS, "shim.dylib"), os.path.join(self.contents, "Frameworks"))
        self.opens(a)
        # Resources may be a link, and its ".." is then not Contents
        os.makedirs(os.path.join(self.contents, "deep", "er"))
        os.rename(self.resources, os.path.join(self.contents, "deep", "er", "Resources"))
        os.symlink("deep/er/Resources", self.resources)
        got, = self.cli("open", a)
        self.assertNotIn("shim.dylib", got)

    def test_no_image_is_opened_for_a_refused_addon(self):
        a = self.addon("app.asar/a.node", "on-cxx.dylib", before=["app.asar/shim.dylib"])
        b = self.addon("app.asar/b.node", "flat.dylib")
        c = self.addon("app.asar/c.node", "flat.dylib", before=["app.asar/shim.dylib", "app.asar/text.dylib"])
        self.library("app.asar/shim.dylib", "shim.dylib")
        self.output("app.asar/text.dylib", "text")
        for first in (a, c):
            got = self.cli("open", first, b)
            self.assertTrue(got[0].startswith("refused "), got)
            self.assertIn("EHTestNode", got[1])

    def test_an_image_that_lacks_a_name(self):
        """found at once, and not when it is first called"""
        a = self.addon("app.asar/a.node", "plain.dylib", before=["app.asar/lacks.dylib"])
        self.library("app.asar/lacks.dylib", "flat.dylib")
        self.refuses(a, "lacks.dylib", "EHTestNode")

    def test_a_library_of_the_system_may_have_its_own(self):
        """/usr/lib/libobjc.A.dylib loads libc++abi, and isn't the bundle's"""
        self.opens(self.addon("app.asar/a.node", "on-objc.dylib"))


if __name__ == "__main__":
    unittest.main()
