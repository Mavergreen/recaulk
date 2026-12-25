# platform: macOS-only -- runs x86_64 programs on 10.9, with its python 2.7 or any 3
# spec: electron/launcher/README.md -- each rule the launcher freezes, against fake runtimes. Whatever is meant to end
#       in the dialog runs the test build, whose dialog program is a fake. The published bytes would run the real one,
#       so every launcher here starts in a sandbox that cannot execute osascript, and a test proves the sandbox holds
#       before any other runs: no mistake here can put a dialog on a screen
#   usage: run.py PROGRAMS-DIR   (launcher, launcher-test, dialog, and the runtimes' dylibs)
from __future__ import print_function
import ctypes
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

BIN = None
SENTENCE = "This app needs Recaulk's Electron runtime. Install Recaulk, then open the app again."


OSASCRIPT = "/usr/bin/osascript"
INSTALLED = "/usr/local/mavergreen/recaulk/libexec/electron/runtime.dylib"


def deny_osascript():
    """In the child, before exec. Exits 97 rather than run anything unconfined."""
    try:
        library = ctypes.CDLL("/usr/lib/system/libsystem_sandbox.dylib")
        error = ctypes.c_char_p()
        profile = '(version 1)(allow default)(deny process-exec (literal "%s"))' % OSASCRIPT
        if library.sandbox_init(profile.encode("ascii"), ctypes.c_uint64(0), ctypes.byref(error)) == 0:
            return
    except Exception:
        pass
    os._exit(97)


def dialog_is_denied():
    code = "import os; os.execv('%s', ['osascript', '-e', 'return 1'])" % OSASCRIPT
    p = subprocess.Popen([sys.executable, "-c", code], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                         preexec_fn=deny_osascript)
    out, err = p.communicate()
    return p.returncode == 1 and out == b"" and b"Operation not permitted" in err


class Launcher(unittest.TestCase):
    def setUp(self):
        self.dir = os.path.realpath(tempfile.mkdtemp(prefix="launcher."))
        self.addCleanup(shutil.rmtree, self.dir)
        shutil.copy(os.path.join(BIN, "dialog"), self.at("dialog"))

    def at(self, *names):
        return os.path.join(self.dir, *names)

    def app(self, path="Some.app", program="launcher-test", name="Some"):
        exe = self.at(path, "Contents", "MacOS", name)
        os.makedirs(os.path.dirname(exe))
        shutil.copy(os.path.join(BIN, program), exe)
        return exe

    def put(self, runtime, where, raw=None):
        """RUNTIME, a dylib of BIN's, or the bytes RAW, as WHERE/runtime.dylib."""
        path = self.at(where, "runtime.dylib")
        os.makedirs(os.path.dirname(path))
        if raw is not None:
            with open(path, "wb") as f:
                f.write(raw)
        else:
            shutil.copy(os.path.join(BIN, runtime + ".dylib"), path)
        return path

    def beside(self, runtime, where=".", raw=None):
        return self.put(runtime, os.path.join(where, "recaulk-electron"), raw)

    def installed(self, runtime="installed"):
        return self.put(runtime, "installed")

    def run_it(self, exe, argv=None, env=None, limit=20, cwd=None, **popen):
        full = {"LAUNCHER_TEST_OUT": self.at("runtime.out"), "PATH": "/usr/bin:/bin"}
        full.update(env or {})
        for name in ("runtime.out", "dialog.out"):
            if os.path.exists(self.at(name)):
                os.unlink(self.at(name))
        popen.setdefault("stderr", subprocess.PIPE)
        popen.setdefault("stdout", subprocess.PIPE)
        first = popen.pop("preexec_fn", None)

        def before():
            deny_osascript()
            # platform: python starts its children with SIGPIPE ignored
            signal.signal(signal.SIGPIPE, signal.SIG_DFL)
            if first:
                first()
        started = time.time()
        p = subprocess.Popen(argv or [exe], executable=exe, env=full, cwd=cwd or self.dir, preexec_fn=before, **popen)
        # platform: python 2.7's wait takes no timeout
        while p.poll() is None and time.time() - started < limit:
            time.sleep(0.02)
        if p.returncode is None:
            p.kill()
            p.wait()
            self.fail("the launcher was still running after %d s" % limit)
        self.took = time.time() - started
        self.stdout = p.stdout.read() if p.stdout else b""
        self.stderr = p.stderr.read() if p.stderr else b""
        for f in (p.stdout, p.stderr):
            if f:
                f.close()
        return p.returncode

    def said(self, name="runtime.out"):
        found = {}
        if os.path.exists(self.at(name)):
            with open(self.at(name)) as f:
                for line in f.read().splitlines():
                    k, _, v = line.partition("=")
                    found.setdefault(k, []).append(v)
        return found

    def assertEntered(self, who, status=0):
        self.assertEqual((status, [who], [who]), (status, self.said().get("loaded"), self.said().get("entered")))
        self.assertEqual({}, self.said("dialog.out"))
        self.assertEqual((b"", b""), (self.stdout, self.stderr))

    def assertRefused(self, status, *tried):
        self.assertEqual(78, status)
        self.assertNotIn("entered", self.said())
        self.assertEqual(["./dialog", "-e", 'display dialog "%s" buttons {"OK"} default button 1 with icon stop'
                          % SENTENCE], self.said("dialog.out").get("argv"))
        self.assertLine(self.stderr, *tried)

    def assertLine(self, said, *tried):
        text = said.decode("utf-8", "replace")
        self.assertTrue(text.startswith("recaulk-electron: no usable runtime: "), repr(text))
        self.assertEqual((1, "\n"), (text.count("\n"), text[-1:]))
        for t in tried:
            self.assertIn(t, text)

    # The published bytes.

    def test_published_hands_over_everything_unchanged(self):
        exe = self.app(program="launcher")
        self.beside("beside")
        argv = ["argv zero", "-psn_0_12345", "", "--flag=a b", "\xc3\xa9", "url://x?y=1&z"]
        status = self.run_it(exe, argv, {"LAUNCHER_TEST_STATUS": "42", "ELECTRON_RUN_AS_NODE": "1", "EMPTY": ""})
        self.assertEqual(42, status)
        self.assertEntered("beside", 42)
        said = self.said()
        self.assertEqual([str(len(argv))], said["argc"])
        self.assertEqual(argv, said["argv"])
        self.assertEqual(["null"], said["argv-end"])
        self.assertEqual(sorted(["LAUNCHER_TEST_STATUS=42", "ELECTRON_RUN_AS_NODE=1", "EMPTY=", "PATH=/usr/bin:/bin",
                                 "LAUNCHER_TEST_OUT=" + self.at("runtime.out")]),
                         sorted(e for e in said["envp"] if not e.startswith("__CF_USER_TEXT_ENCODING=")))
        for k, v in (("argv-same", "yes"), ("envp-same", "yes"), ("scope", "local"), ("main-thread", "yes"), ("sigpipe", "default"),
                     ("sigusr1", "open"), ("stdio", "open open open ")):
            self.assertEqual([v], said[k], k)

    def test_published_finds_the_runtime_beside_apps_with_awkward_paths(self):
        for d in ("a dir/with spaces", "quo'te \"double\" $(x) `y` %s %n", "\xc3\xa9",
                  "private/var/folders/zz/T/AppTranslocation/0F-1E/d", "Outer.app/Contents/MacOS"):
            exe = self.app(d + "/My App's \"x\".app", "launcher", "My App's \"x\"")
            self.beside("beside", d)
            self.assertEqual(0, self.run_it(exe))
            self.assertEntered("beside")

    def test_the_case_of_the_bundle_names_does_not_matter(self):
        exe = self.at("odd.APP", "contents", "macos", "some")
        os.makedirs(os.path.dirname(exe))
        shutil.copy(os.path.join(BIN, "launcher"), exe)
        self.beside("beside")
        for typed in (exe, self.at("ODD.app", "Contents", "MacOS", "Some")):
            if os.path.exists(typed):
                self.assertEqual(0, self.run_it(typed))
                self.assertEntered("beside")

    def test_published_started_through_links_and_relative_paths(self):
        exe = self.app("apps/Some.app", "launcher")
        self.beside("beside", "apps")
        os.makedirs(self.at("bin"))
        os.symlink(exe, self.at("bin", "some"))
        os.symlink("../apps/Some.app", self.at("bin", "Linked.app"))
        for start, cwd in ((self.at("bin", "some"), "."), ("./some", "bin"), ("../apps/Some.app/Contents/MacOS/Some", "bin"),
                           ("./Some", "apps/Some.app/Contents/MacOS"), (self.at("bin/Linked.app/Contents/MacOS/Some"), "."),
                           ("apps/../apps//Some.app/./Contents/MacOS/Some", ".")):
            self.assertEqual(0, self.run_it(start, cwd=self.at(cwd)), start)
            self.assertEntered("beside")
            self.assertEqual(0, self.run_it(start, ["no such name"], cwd=self.at(cwd)), start)
            self.assertEntered("beside")

    def test_published_runs_with_closed_stdio_and_leaves_it_to_the_runtime(self):
        exe = self.app(program="launcher")
        self.beside("beside")
        self.assertEqual(0, self.run_it(exe, preexec_fn=lambda: os.closerange(0, 3), stdout=None, stderr=None, close_fds=False))
        self.assertEqual(["closed closed closed "], self.said()["stdio"])

    def test_published_runs_after_codesign(self):
        if subprocess.call("/usr/bin/codesign -h 2>&1 | grep -q Usage", shell=True):
            self.skipTest("no codesign")
        exe = self.app(program="launcher")
        self.beside("beside")
        subprocess.check_output(["/usr/bin/codesign", "-s", "-", "-i", "dev.mavergreen.test.some", exe],
                                stderr=subprocess.STDOUT)
        subprocess.check_output(["/usr/bin/codesign", "-v", "-v", exe], stderr=subprocess.STDOUT)
        self.assertEqual(0, self.run_it(exe))
        self.assertEntered("beside")

    def test_published_refuses(self):
        if os.path.exists(INSTALLED):
            self.skipTest("a runtime is installed here, and the published bytes would start it")
        self.assertEqual(78, self.run_it(self.app(program="launcher")))
        self.assertLine(self.stderr, self.at("recaulk-electron/runtime.dylib") + ": No such file or directory; "
                        + INSTALLED + ": No such file or directory\n")

    # Which runtime.

    def test_the_runtime_beside_the_app_comes_first(self):
        exe = self.app()
        self.beside("beside")
        self.installed()
        self.assertEqual(0, self.run_it(exe))
        self.assertEntered("beside")

    def test_the_installed_runtime_is_second(self):
        exe = self.app()
        self.installed()
        self.assertEqual(0, self.run_it(exe))
        self.assertEntered("installed")

    def test_a_runtime_that_cannot_load_gives_way_to_the_installed_one(self):
        self.installed()
        with open(os.path.join(BIN, "beside.dylib"), "rb") as f:
            whole = f.read()
        broken = {"empty": b"", "junk": b"not a library\n" * 400, "cut": whole[:5000], "unbound": None,
                  "other-arch": whole[:4] + b"\x0c\x00\x00\x01" + whole[8:]}
        for name in sorted(broken):
            exe = self.app(name + "/Some.app")
            self.beside("unbound", name, broken[name])
            self.assertEqual(0, self.run_it(exe), name)
            self.assertEntered("installed")

    def test_what_is_not_a_readable_file_gives_way_without_waiting(self):
        self.installed()
        makers = {"directory": os.makedirs, "fifo": os.mkfifo, "dangling": lambda p: os.symlink("/nowhere/at/all", p),
                  "loop": lambda p: os.symlink("runtime.dylib", p), "null": lambda p: os.symlink("/dev/null", p)}
        for name in sorted(makers):
            exe = self.app(name + "/Some.app")
            os.makedirs(self.at(name, "recaulk-electron"))
            makers[name](self.at(name, "recaulk-electron", "runtime.dylib"))
            self.assertEqual(0, self.run_it(exe, limit=5), name)
            self.assertEntered("installed")
        if os.getuid() != 0:
            exe = self.app("unreadable/Some.app")
            os.chmod(self.beside("beside", "unreadable"), 0)
            self.assertEqual(0, self.run_it(exe))
            self.assertEntered("installed")

    def test_a_link_to_a_runtime_is_a_runtime(self):
        exe = self.app()
        os.makedirs(self.at("recaulk-electron"))
        os.symlink(self.put("beside", "elsewhere"), self.at("recaulk-electron", "runtime.dylib"))
        self.assertEqual(0, self.run_it(exe))
        self.assertEntered("beside")

    def test_beside_means_the_real_app_not_the_link(self):
        exe = self.app("real/Some.app")
        os.makedirs(self.at("links"))
        os.symlink(self.at("real", "Some.app"), self.at("links", "Some.app"))
        self.beside("beside", "links")
        self.installed()
        self.assertEqual(0, self.run_it(self.at("links/Some.app/Contents/MacOS/Some")))
        self.assertEntered("installed")
        self.assertTrue(exe)

    def test_only_an_app_bundle_has_a_beside(self):
        self.installed()
        for i, path in enumerate(("Some", "Some.bundle", "Some.app.old")):
            self.beside("beside", str(i))
            self.assertEqual(0, self.run_it(self.app("%d/%s" % (i, path))))
            self.assertEntered("installed")
        os.makedirs(self.at("loose/Some.app/Contents/Resources"))
        self.beside("beside", "loose")
        for loose in ("loose/tool", "loose/Some.app/Contents/Resources/tool", "loose/Some.app/tool"):
            shutil.copy(os.path.join(BIN, "launcher-test"), self.at(loose))
            self.assertEqual(0, self.run_it(self.at(loose)))
            self.assertEntered("installed")

    def test_no_variable_names_a_runtime(self):
        exe = self.app()
        self.put("other", "other")
        self.put("other", "home/lib")
        for name in ("DYLD_FALLBACK_LIBRARY_PATH", "RECAULK_ELECTRON", "RECAULK_RUNTIME", "HOME"):
            where = self.at("home") if name == "HOME" else self.at("other")
            self.assertRefused(self.run_it(exe, env={name: where}), "No such file or directory")
            self.assertEqual({}, self.said())
        self.beside("beside")
        # platform: DYLD_LIBRARY_PATH makes 10.9's dyld load another file for an absolute path, before anything the
        #           launcher can do; that file's initializers run, and the launcher never enters it
        status = self.run_it(exe, env={"DYLD_LIBRARY_PATH": self.at("other")})
        self.assertRefused(status, self.at("recaulk-electron/runtime.dylib") + ": another file was loaded in its place")

    # Refusing.

    def test_nothing_installed(self):
        # a descriptor the launcher inherited, for the dialog not to
        status = self.run_it(self.app(), preexec_fn=lambda: os.dup2(0, 9), close_fds=False)
        self.assertRefused(status, "./installed/runtime.dylib: No such file or directory",
                           self.at("recaulk-electron/runtime.dylib") + ": No such file or directory; ")
        said = self.said("dialog.out")
        self.assertEqual(["0:null 1:null 2:null "], said["fds"])
        self.assertEqual(["PATH=/usr/bin:/bin:/usr/sbin:/sbin"],
                         [e for e in said["envp"] if not e.startswith("__CF_USER_TEXT_ENCODING=")])
        self.assertEqual(b"", self.stdout)

    def test_both_broken_names_both_on_one_line(self):
        exe = self.app("new\nline \xc3\xa9 %s%n/Some.app")
        self.beside(None, os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(exe)))), b"junk")
        self.installed("unbound")
        self.assertRefused(self.run_it(exe), "new line ", " %s%n/recaulk-electron/runtime.dylib: dlopen(",
                           "; ./installed/runtime.dylib: dlopen(", "recaulk_test_symbol_nobody_defines")

    def test_a_library_that_is_not_the_runtime_ends_the_search(self):
        exe = self.app()
        self.beside("noentry")
        self.installed()
        status = self.run_it(exe)
        self.assertEqual(["noentry"], self.said().get("loaded"))
        self.assertRefused(status, self.at("recaulk-electron/runtime.dylib") + ": dlsym(")
        self.assertNotIn(b"./installed", self.stderr)

    def test_the_installed_library_is_not_the_runtime(self):
        self.installed("noentry")
        self.assertRefused(self.run_it(self.app()), "./installed/runtime.dylib: dlsym(")

    def test_the_dialog_fails_or_is_missing(self):
        exe = self.app()
        with open(self.at("dialog.mode"), "w") as f:
            f.write("fail")
        self.assertRefused(self.run_it(exe))
        os.chmod(self.at("dialog"), 0o644)
        self.assertEqual(78, self.run_it(exe))
        self.assertLine(self.stderr)
        os.unlink(self.at("dialog"))
        self.assertEqual(78, self.run_it(exe))
        self.assertLine(self.stderr)

    def test_a_hung_dialog_is_ended(self):
        with open(self.at("dialog.mode"), "w") as f:
            f.write("hang")
        for blocked in (False, True):
            def before():
                if blocked:
                    signal.signal(signal.SIGALRM, signal.SIG_IGN)
                    signal.signal(signal.SIGCHLD, signal.SIG_IGN)
                    # platform: python 2.7 has no sigprocmask; 3 is 10.9's SIG_SETMASK
                    ctypes.CDLL(None).sigprocmask(3, ctypes.byref(ctypes.c_uint32(0xffffffff)), None)
            status = self.run_it(self.app("%s/Some.app" % blocked), preexec_fn=before)
            self.assertRefused(status)
            self.assertTrue(2.5 < self.took < 10, self.took)
            self.assertEqual(["default"], self.said("dialog.out")["signals"])
            pid = int(self.said("dialog.out")["pid"][0])
            deadline = time.time() + 5
            while time.time() < deadline:
                try:
                    os.kill(pid, 0)
                except OSError:
                    break
                time.sleep(0.05)
            else:
                os.kill(pid, signal.SIGKILL)
                self.fail("the dialog program outlived the launcher")

    def test_closed_stdio(self):
        for closed in ((0, 1, 2), (0,), (1,), (2,)):
            status = self.run_it(self.app("%s/Some.app" % (closed,)), close_fds=False,
                                 preexec_fn=lambda: [os.close(fd) for fd in closed])
            self.assertEqual(78, status)
            self.assertEqual(["0:null 1:null 2:null "], self.said("dialog.out")["fds"])
            if 2 not in closed:
                self.assertLine(self.stderr)

    def test_a_stderr_nobody_reads(self):
        exe = self.app()
        r, w = os.pipe()
        os.close(r)
        self.assertEqual(78, self.run_it(exe, stderr=w))
        os.close(w)
        self.assertEqual(["default"], self.said("dialog.out")["signals"])
        r, w = os.pipe()
        import fcntl
        flags = fcntl.fcntl(w, fcntl.F_GETFL)
        fcntl.fcntl(w, fcntl.F_SETFL, flags | os.O_NONBLOCK)
        try:
            while True:
                os.write(w, b"x" * 512)
        except OSError:
            fcntl.fcntl(w, fcntl.F_SETFL, flags)
        self.assertEqual(78, self.run_it(exe, stderr=w))
        self.assertTrue(0.8 < self.took < 5, self.took)
        self.assertIn("argv", self.said("dialog.out"))
        os.close(r)
        os.close(w)

    def test_an_empty_argv(self):
        exe = self.app()
        launch = os.path.join(BIN, "empty-argv")
        self.assertEqual(78, self.run_it(launch, ["empty-argv", exe]))
        self.assertLine(self.stderr)
        self.installed()
        self.assertEqual(0, self.run_it(launch, ["empty-argv", exe]))
        self.assertEqual((["0"], ["null"]), (self.said()["argc"], self.said()["argv-end"]))

    def test_the_system_log_has_the_line(self):
        exe = self.app("logged-%d/Some.app" % os.getpid())
        self.assertEqual(78, self.run_it(exe))
        wanted = self.stderr.decode("utf-8").rstrip("\n")
        deadline = time.time() + 10
        while time.time() < deadline:
            log = subprocess.check_output(["/usr/bin/syslog", "-k", "Sender", "Some", "-k", "Time", "ge", "-60"])
            if wanted in log.decode("utf-8", "replace"):
                return
            time.sleep(0.3)
        self.fail("the system log lacks %r" % wanted)


if __name__ == "__main__":
    BIN = os.path.realpath(sys.argv.pop(1))
    if not dialog_is_denied():
        sys.exit("FAIL: the sandbox does not stop osascript, so no launcher runs here")
    unittest.main()
