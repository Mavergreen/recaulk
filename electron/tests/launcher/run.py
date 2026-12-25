# platform: macOS-only -- runs x86_64 programs on 10.9, with its python 2.7 or any 3
# spec: electron/launcher/README.md -- each rule the launcher freezes, against fake runtimes. Whatever is meant to end
#       in the dialog runs the test build, whose dialog program is a fake. The published bytes would run the real one,
#       so every launcher here starts in a sandbox that cannot execute osascript, and a test proves the sandbox holds
#       before any other runs: no mistake here can put a dialog on a screen
# platform: 10.9's taskgated crashes on a program at a path of 1018 bytes or more, and unrelated processes die with it
#           (measured 2026-12-25), so a machine someone uses gets only ordinary apps at short, plain paths, which
#           run_it enforces; awkward ones run where the mavericks-vm guest's marker is
#   usage: run.py published|here|guest PROGRAMS-DIR   (launcher, launcher-test, dialog, and the runtimes' dylibs)
from __future__ import print_function
import ctypes
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

BIN = None
GUEST = False
# spec: electron/tests/probes/guest-run.sh -- only a disposable mavericks-vm guest has it
MARKER = "/usr/local/sbin/guest-macosx-shutdown"
SENTENCE = "This app needs Recaulk's Electron runtime. Install the latest Recaulk, then open the app again."


OSASCRIPT = "/usr/bin/osascript"
LOGGER = "/usr/bin/logger"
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
    """Asked the way the launcher starts it; were it allowed, the script would only return a number."""
    p = subprocess.Popen([os.path.join(BIN, "spawn-osascript")], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                         preexec_fn=deny_osascript)
    return p.communicate() == (b"posix_spawn: Operation not permitted\n", b"") and p.returncode == 1


def alive(pid):
    try:
        os.kill(pid, 0)
    except OSError:
        return False
    return True


PLIST = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>%s</string>
<key>CFBundleIdentifier</key><string>dev.mavergreen.test.some</string>
<key>CFBundlePackageType</key><string>APPL</string></dict></plist>
"""


class Base(unittest.TestCase):
    def setUp(self):
        self.dir = os.path.realpath(tempfile.mkdtemp(prefix="launcher."))
        self.addCleanup(shutil.rmtree, self.dir)
        self.addCleanup(self.end_dialog)
        shutil.copy(os.path.join(BIN, "dialog"), self.at("dialog"))

    def end_dialog(self):
        """No fake dialog outlives its test, however the test ends; one that would have fails it."""
        for pid in self.said("dialog.out").get("pid", []):
            deadline = time.time() + 2
            while self.is_dialog(pid):
                if time.time() > deadline:
                    os.kill(int(pid), signal.SIGKILL)
                    self.fail("the test left its dialog program running")
                time.sleep(0.05)

    def is_dialog(self, pid):
        p = subprocess.Popen(["/bin/ps", "-o", "command=", "-p", pid], stdout=subprocess.PIPE)
        return p.communicate()[0].startswith(b"./dialog")

    def end_launcher(self, p):
        if p.poll() is None:
            p.kill()
            p.wait()

    def at(self, *names):
        return os.path.join(self.dir, *names)

    def app(self, path="Some.app", program="launcher-test", name="Some"):
        exe = self.at(path, "Contents", "MacOS", name)
        os.makedirs(os.path.dirname(exe))
        shutil.copy(os.path.join(BIN, program), exe)
        with open(self.at(path, "Contents", "Info.plist"), "w") as f:
            f.write(PLIST % name)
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

    def run_it(self, exe, argv=None, env=None, limit=20, cwd=None, watch=None, **popen):
        real = os.path.realpath(os.path.join(cwd or self.dir, exe))
        if not GUEST and (len(real) > 400 or not re.match(r"[A-Za-z0-9 ._/+-]+\Z", real)):
            self.fail("not a path to start a program from here, only on the guest: %r" % real)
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
        self.addCleanup(self.end_launcher, p)
        # platform: python 2.7's wait takes no timeout
        while p.poll() is None and time.time() - started < limit:
            time.sleep(0.02)
            if watch:
                watch(p)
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
                          ' giving up after 3' % SENTENCE], self.said("dialog.out").get("argv"))
        self.assertLine(self.stderr, *tried)

    def assertRefusedWithoutDialog(self, status, *tried):
        self.assertEqual(78, status)
        self.assertNotIn("entered", self.said())
        self.assertLine(self.stderr, *tried)
        # a dialog program nobody waited for would still be starting
        time.sleep(0.5)
        self.assertEqual({}, self.said("dialog.out"))

    def assertQuick(self, bound, launch):
        """LAUNCH runs the launcher and checks all it did but the time. The guest can be slow, and python's own start is
        in the time, so one run of three within BOUND seconds is enough; what LAUNCH checks holds for every run."""
        times = []
        while len(times) < 3:
            launch()
            times.append(self.took)
            if self.took < bound:
                return
        self.fail("no run took less than %s s: %s" % (bound, times))

    def assertNoBeside(self, exe):
        """EXE runs in a directory with a good runtime at recaulk-electron, and does not look at it."""
        self.assertRefused(self.run_it(exe), "./installed/runtime.dylib: No such file or directory\n")
        self.assertEqual({}, self.said())

    def assertLine(self, said, *tried):
        text = said.decode("utf-8", "replace")
        self.assertTrue(text.startswith("recaulk-electron: no usable runtime: "), repr(text))
        self.assertEqual((1, "\n"), (text.count("\n"), text[-1:]))
        for t in tried:
            self.assertIn(t, text)


class Published(Base):
    """The published bytes, which look at the real installed path first, so nothing may be there."""

    def setUp(self):
        self.assertFalse(os.path.lexists(INSTALLED), "a runtime is installed, and the published bytes would start it")
        Base.setUp(self)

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

    def test_published_finds_the_runtime_beside_apps_with_ordinary_paths(self):
        for d in ("a dir/with spaces", "private/var/folders/zz/T/AppTranslocation/0F-1E/d"):
            exe = self.app(d + "/My App.app", "launcher", "My App")
            self.beside("beside", d)
            self.assertEqual(0, self.run_it(exe))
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
        # platform: 10.9's codesign signs through the Command Line Tools' codesign_allocate, and /usr/bin/codesign_allocate
        #           is only a stand-in for that one, so this looks for the file and starts neither
        allocate = "/Library/Developer/CommandLineTools/usr/bin/codesign_allocate"
        if not os.access(allocate, os.X_OK):
            self.skipTest("signing needs the Command Line Tools, and there is no " + allocate)
        exe = self.app(program="launcher")
        self.beside("beside")
        subprocess.check_output(["/usr/bin/codesign", "-s", "-", "-i", "dev.mavergreen.test.some", exe],
                                stderr=subprocess.STDOUT)
        subprocess.check_output(["/usr/bin/codesign", "-v", "-v", exe], stderr=subprocess.STDOUT)
        self.assertEqual(0, self.run_it(exe))
        self.assertEntered("beside")

    def test_published_refuses(self):
        self.assertEqual(78, self.run_it(self.app(program="launcher")))
        self.assertLine(self.stderr, INSTALLED + ": No such file or directory; "
                        + self.at("recaulk-electron/runtime.dylib") + ": No such file or directory\n")

    def test_published_refuses_at_once_when_asked_to_run_as_node(self):
        exe = self.app(program="launcher")

        # this can't tell whether the published bytes try to show a dialog: theirs is osascript, which the sandbox denies
        # and which leaves no dialog.out. The test build, from the same source, shows that (test_as_node_*)
        def launch():
            self.assertEqual(78, self.run_it(exe, env={"ELECTRON_RUN_AS_NODE": "1"}))
            self.assertLine(self.stderr, INSTALLED + ": No such file or directory; ")
        self.assertQuick(2, launch)


class Launcher(Base):
    # Which runtime.

    def test_the_installed_runtime_comes_first(self):
        exe = self.app()
        self.beside("beside")
        self.installed()
        self.assertEqual(0, self.run_it(exe))
        self.assertEntered("installed")

    def test_the_runtime_beside_the_app_runs_when_nothing_is_installed(self):
        exe = self.app()
        self.beside("beside")
        self.assertEqual(0, self.run_it(exe))
        self.assertEntered("beside")

    def test_an_installed_recaulk_without_a_runtime_is_nothing_installed(self):
        for name, make in (("no-file", os.makedirs), ("no-directory", lambda p: open(p, "w").close())):
            os.makedirs(self.at(name))
            exe = self.app(name + "/Some.app")
            self.beside("beside", name)
            make(self.at(name, "installed"))
            self.assertEqual(0, self.run_it(exe, cwd=self.at(name)), name)
            self.assertEntered("beside")

    def test_an_installed_runtime_that_refuses_the_app_is_the_answer(self):
        exe = self.app()
        self.beside("beside")
        self.installed()
        self.assertEqual(78, self.run_it(exe, env={"LAUNCHER_TEST_STATUS": "78"}))
        self.assertEntered("installed", 78)

    def assertStops(self, reason, loaded=None):
        """The installed runtime is unusable, there is a good one beside the app, and the launcher does not try it."""
        exe = self.app()
        self.beside("beside")
        status = self.run_it(exe)
        self.assertRefused(status, "./installed/runtime.dylib: " + reason)
        self.assertEqual(loaded, self.said().get("loaded"))
        self.assertNotIn(b"recaulk-electron/", self.stderr)
        shutil.rmtree(self.at("Some.app"))
        shutil.rmtree(self.at("recaulk-electron"))

    def test_a_damaged_installed_runtime_stops_the_search(self):
        with open(os.path.join(BIN, "installed.dylib"), "rb") as f:
            whole = f.read()
        for raw in (b"", b"not a library\n" * 400, whole[:5000], whole[:4] + b"\x0c\x00\x00\x01" + whole[8:], None):
            self.put("unbound", "installed", raw)
            self.assertStops("dlopen(")
            shutil.rmtree(self.at("installed"))
        self.installed("noentry")
        self.assertStops("dlsym(", ["noentry"])

    def test_whatever_is_at_the_installed_path_stops_the_search_without_waiting(self):
        path = self.at("installed", "runtime.dylib")
        makers = ((os.mkdir, "not a regular file"), (os.mkfifo, "not a regular file"),
                  (lambda p: os.symlink("/dev/null", p), "not a regular file"),
                  (lambda p: os.symlink("/nowhere/at/all", p), "a symbolic link to nothing"),
                  (lambda p: os.symlink("runtime.dylib", p), "Too many levels of symbolic links"))
        for make, reason in makers:
            os.mkdir(self.at("installed"))
            make(path)
            self.assertStops(reason)
            shutil.rmtree(self.at("installed"))
        if os.getuid() != 0:
            os.chmod(self.installed(), 0)
            self.assertStops("dlopen(")
            self.addCleanup(os.chmod, self.at("installed"), 0o755)
            os.chmod(self.at("installed"), 0)
            self.assertStops("Permission denied")

    def test_a_dangling_link_above_the_installed_path_is_nothing_installed(self):
        exe = self.app()
        self.beside("beside")
        os.symlink("/nowhere/at/all", self.at("installed"))
        self.assertEqual(0, self.run_it(exe))
        self.assertEntered("beside")

    def test_an_unusable_runtime_beside_the_app_is_named_after_the_installed_one(self):
        makers = {"junk": (lambda p: shutil.copy(self.at("junk.txt"), p), "dlopen("),
                  "fifo": (os.mkfifo, "not a regular file"),
                  "dangling": (lambda p: os.symlink("/nowhere/at/all", p), "a symbolic link to nothing"),
                  "noentry": (lambda p: shutil.copy(os.path.join(BIN, "noentry.dylib"), p), "dlsym(")}
        with open(os.path.join(self.dir, "junk.txt"), "w") as f:
            f.write("not a library\n" * 400)
        for name in sorted(makers):
            make, reason = makers[name]
            exe = self.app(name + "/Some.app")
            os.makedirs(self.at(name, "recaulk-electron"))
            path = self.at(name, "recaulk-electron", "runtime.dylib")
            make(path)
            self.assertRefused(self.run_it(exe), "./installed/runtime.dylib: No such file or directory; " + path
                               + ": " + reason)

    def test_a_link_to_a_runtime_is_a_runtime(self):
        exe = self.app()
        for who, where in (("beside", "recaulk-electron"), ("installed", "installed")):
            os.makedirs(self.at(where))
            os.symlink(self.put(who, "real-" + who), self.at(where, "runtime.dylib"))
            self.assertEqual(0, self.run_it(exe))
            self.assertEntered(who)

    def test_a_program_outside_a_bundle_has_no_beside(self):
        self.beside("beside")
        shutil.copy(os.path.join(BIN, "launcher-test"), self.at("tool"))
        self.assertNoBeside(self.at("tool"))

    def test_beside_means_the_real_app_not_the_link(self):
        self.app("real/Some.app")
        os.makedirs(self.at("links"))
        os.symlink(self.at("real", "Some.app"), self.at("links", "Some.app"))
        self.beside("beside", "links")
        self.assertRefused(self.run_it(self.at("links/Some.app/Contents/MacOS/Some")),
                           "; " + self.at("real/recaulk-electron/runtime.dylib") + ": No such file or directory\n")
        self.assertEqual({}, self.said())

    def test_the_entry_must_be_in_the_file_itself(self):
        self.installed("reexport")
        shutil.copy(os.path.join(BIN, "entry.dylib"), self.at("installed", "entry.dylib"))
        self.assertStops("the entry is not defined in this file\n", ["entry"])

    def test_no_variable_names_a_runtime(self):
        exe = self.app()
        self.put("other", "other")
        self.put("other", "home/lib")
        for name in ("DYLD_FALLBACK_LIBRARY_PATH", "RECAULK_ELECTRON", "RECAULK_RUNTIME", "HOME"):
            where = self.at("home") if name == "HOME" else self.at("other")
            self.assertRefused(self.run_it(exe, env={name: where}), "No such file or directory")
            self.assertEqual({}, self.said())

    # Refusing.

    def test_nothing_installed(self):
        # a descriptor the launcher inherited, for the dialog not to
        status = self.run_it(self.app(), preexec_fn=lambda: os.dup2(0, 9), close_fds=False)
        self.assertRefused(status, "./installed/runtime.dylib: No such file or directory; "
                           + self.at("recaulk-electron/runtime.dylib") + ": No such file or directory\n")
        said = self.said("dialog.out")
        self.assertEqual(["0:null 1:null 2:null "], said["fds"])
        self.assertEqual(["PATH=/usr/bin:/bin:/usr/sbin:/sbin"],
                         [e for e in said["envp"] if not e.startswith("__CF_USER_TEXT_ENCODING=")])
        self.assertEqual(b"", self.stdout)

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
            self.assertTrue(2.5 < self.took < 15, self.took)
            self.assertEqual(["default"], self.said("dialog.out")["signals"])
            pid = int(self.said("dialog.out")["pid"][0])
            deadline = time.time() + 5
            while time.time() < deadline:
                if not alive(pid):
                    break
                time.sleep(0.05)
            else:
                self.fail("the dialog program outlived the launcher")

    def test_the_dialog_of_a_killed_launcher_ends_itself(self):
        with open(self.at("dialog.mode"), "w") as f:
            f.write("wait")
        status = self.run_it(self.app(), watch=lambda p: self.said("dialog.out") and p.terminate())
        self.assertEqual(-signal.SIGTERM, status)
        pid = int(self.said("dialog.out")["pid"][0])
        self.assertTrue(alive(pid))
        deadline = time.time() + 8
        while alive(pid):
            self.assertTrue(time.time() < deadline, "the dialog program has no limit of its own")
            time.sleep(0.05)

    def test_a_stuck_system_log_does_not_cost_the_dialog(self):
        status = self.run_it(self.app(), env={"DYLD_INSERT_LIBRARIES": os.path.join(BIN, "stuck-syslog.dylib")})
        self.assertRefused(status)
        self.assertTrue(2.5 < self.took < 15, self.took)

    # Asked to run as Node: the same line, and no dialog.

    def test_as_node_with_no_runtime_is_refused_at_once(self):
        for value in ("1", "0", " "):
            exe = self.app("%d/Some.app" % ord(value))
            self.assertQuick(2, lambda: self.assertRefusedWithoutDialog(
                self.run_it(exe, env={"ELECTRON_RUN_AS_NODE": value}), "./installed/runtime.dylib: No such file or directory; "))

    def test_as_node_set_to_nothing_gets_the_dialog(self):
        self.assertRefused(self.run_it(self.app(), env={"ELECTRON_RUN_AS_NODE": ""}))

    def test_as_node_a_stuck_system_log_does_not_hold_the_launcher(self):
        exe = self.app()

        def launch():
            self.assertRefusedWithoutDialog(self.run_it(exe, env={
                "ELECTRON_RUN_AS_NODE": "1", "DYLD_INSERT_LIBRARIES": os.path.join(BIN, "stuck-syslog.dylib")}))
            self.assertTrue(self.took > 0.8, self.took)
        # the test build's limit for a dialog is 3 seconds
        self.assertQuick(2.8, launch)

    def test_as_node_a_good_runtime_runs_the_same(self):
        exe = self.app()
        for where in ("installed", "beside"):
            getattr(self, where)(where)
            seen = []
            for env in ({}, {"ELECTRON_RUN_AS_NODE": "1"}):
                self.assertEqual(42, self.run_it(exe, env=dict(env, LAUNCHER_TEST_STATUS="42")))
                self.assertEntered(where, 42)
                said = self.said()
                self.assertEqual(["ELECTRON_RUN_AS_NODE=1"] if env else [],
                                 [e for e in said["envp"] if e.startswith("ELECTRON_")])
                said["envp"] = sorted(e for e in said["envp"] if not e.startswith("ELECTRON_"))
                seen.append(said)
            self.assertEqual(seen[0], seen[1])
            shutil.rmtree(self.at("installed" if where == "installed" else "recaulk-electron"))

    def test_as_node_the_search_is_the_same(self):
        exe = self.app()
        self.beside("beside")
        self.put("junk", "installed", b"junk")
        self.assertRefusedWithoutDialog(self.run_it(exe, env={"ELECTRON_RUN_AS_NODE": "1"}), "./installed/runtime.dylib: dlopen(")
        self.assertNotIn(b"recaulk-electron/", self.stderr)
        self.assertEqual({}, self.said())

    def test_closed_stdio(self):
        for closed in ((0, 1, 2), (0,), (1,), (2,)):
            status = self.run_it(self.app("closed-%s/Some.app" % "-".join(map(str, closed))), close_fds=False,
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
        self.assertTrue(2.8 < self.took < 15, self.took)
        self.assertIn("argv", self.said("dialog.out"))

        def launch():
            self.assertEqual(78, self.run_it(exe, stderr=w, env={"ELECTRON_RUN_AS_NODE": "1"}))
            self.assertTrue(self.took > 0.8, self.took)
            self.assertEqual({}, self.said("dialog.out"))
        # the test build's limit for stderr is 3 seconds when there is a dialog
        self.assertQuick(2.8, launch)
        os.close(r)
        os.close(w)

    def in_system_log(self, sender, wanted):
        """Whether SENDER's line WANTED can be read back from the system log within 10 seconds."""
        deadline = time.time() + 10
        while time.time() < deadline:
            p = subprocess.Popen(["/usr/bin/syslog", "-k", "Sender", sender, "-k", "Time", "ge", "-60"],
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            if wanted in p.communicate()[0].decode("utf-8", "replace"):
                return True
            time.sleep(0.3)
        return False

    def test_the_system_log_has_the_line(self):
        control = "control %s" % self.dir
        subprocess.call([LOGGER, "-p", "user.err", "-t", "launcher-control", control])
        # run as Node, the launcher gives a slow syslogd one second and may lose the line, so one run of three is enough
        for name, env, runs in (("dialog", {}, 1), ("node", {"ELECTRON_RUN_AS_NODE": "1"}, 3)):
            exe = self.app("logged-%s-%d/Some.app" % (name, os.getpid()))
            found = False
            while runs and not found:
                self.assertEqual(78, self.run_it(exe, env=env))
                wanted = self.stderr.decode("utf-8").rstrip("\n")
                found = self.in_system_log("Some", wanted)
                runs -= 1
            if found:
                continue
            if not self.in_system_log("launcher-control", control):
                self.skipTest("not tested: what logger sends can't be read back from the system log here either")
            self.fail("the system log lacks %r" % wanted)


class Guest(Base):
    """Launches no machine someone uses should see: see the top of this file."""

    def test_apps_with_awkward_paths(self):
        for d in ("a dir/with spaces", "quo'te \"double\" $(x) `y` %s %n", "\xc3\xa9",
                  "Outer.app/Contents/MacOS"):
            exe = self.app(d + "/My App's \"x\".app", name="My App's \"x\"")
            self.beside("beside", d)
            self.assertEqual(0, self.run_it(exe))
            self.assertEntered("beside")

    def test_the_case_of_the_bundle_names_does_not_matter(self):
        exe = self.at("odd.APP", "contents", "macos", "some")
        os.makedirs(os.path.dirname(exe))
        shutil.copy(os.path.join(BIN, "launcher-test"), exe)
        self.beside("beside")
        for typed in (exe, self.at("ODD.app", "Contents", "MacOS", "Some")):
            if os.path.exists(typed):
                self.assertEqual(0, self.run_it(typed))
                self.assertEntered("beside")

    def test_only_an_app_bundle_has_a_beside(self):
        for i, path in enumerate(("Some", "Some.bundle", "Some.app.old")):
            self.beside("beside", str(i))
            self.assertNoBeside(self.app("%d/%s" % (i, path)))
        os.makedirs(self.at("loose/Some.app/Contents/Resources"))
        self.beside("beside", "loose")
        for loose in ("loose/Some.app/Contents/Resources/tool", "loose/Some.app/tool"):
            shutil.copy(os.path.join(BIN, "launcher-test"), self.at(loose))
            self.assertNoBeside(self.at(loose))

    def test_an_empty_argv(self):
        exe = self.app()
        launch = os.path.join(BIN, "empty-argv")
        self.assertEqual(78, self.run_it(launch, ["empty-argv", exe]))
        self.assertLine(self.stderr)
        self.installed()
        self.assertEqual(0, self.run_it(launch, ["empty-argv", exe]))
        self.assertEqual((["0"], ["null"]), (self.said()["argc"], self.said()["argv-end"]))

    def test_control_characters_in_a_path_stay_on_one_line(self):
        exe = self.app("new\nline \xc3\xa9 %s%n/Some.app")
        self.beside(None, "new\nline \xc3\xa9 %s%n", b"junk")
        self.assertRefused(self.run_it(exe), "new line ", " %s%n/recaulk-electron/runtime.dylib: dlopen(")

    def test_no_library_path_replaces_the_runtime(self):
        exe = self.app()
        self.put("other", "other")
        self.beside("beside")
        # platform: DYLD_LIBRARY_PATH makes 10.9's dyld load another file for an absolute path, before anything the
        #           launcher can do; that file's initializers run, and the launcher never enters it
        status = self.run_it(exe, env={"DYLD_LIBRARY_PATH": self.at("other")})
        self.assertRefused(status, self.at("recaulk-electron/runtime.dylib") + ": the entry is not defined in this file")

    @unittest.skipUnless(os.environ.get("RECAULK_LAUNCHER_LONG_PATHS") == "1",
                         "a path of about 1018 bytes crashes taskgated, which can kill the tests beside this one: "
                         "set RECAULK_LAUNCHER_LONG_PATHS=1 on a guest that runs nothing else")
    def test_a_beside_too_long_to_open_is_named(self):
        # platform: 10.9 opens paths up to 1023 bytes; the program's own stays under the 1018 that crash taskgated
        parent = self.dir
        while len(parent) < 993:
            parent += "/" + "d" * min(200, 993 - len(parent) - 1 or 1)
        exe = self.app(parent[len(self.dir) + 1:] + "/S.app", name="S")
        self.assertTrue(len(exe) < 1018 and len(parent + "/recaulk-electron/runtime.dylib") > 1023)
        self.assertRefused(self.run_it(exe), "; " + parent + "/recaulk-electron/runtime.dylib: File name too long\n")


if __name__ == "__main__":
    where = sys.argv.pop(1)
    BIN = os.path.realpath(sys.argv.pop(1))
    GUEST = os.access(MARKER, os.X_OK)
    if where == "guest" and not GUEST:
        print("SKIP: no %s: these launches can harm a machine someone uses, so they run only on a disposable guest" % MARKER)
        sys.exit(77)
    if where == "published" and os.path.lexists(INSTALLED):
        why = "%s is there, and the published bytes would start it" % INSTALLED
        if GUEST:
            sys.exit("FAIL: %s; the guest runs this before the pkg is installed" % why)
        print("SKIP: %s; the guest runs these before the pkg is installed" % why)
        sys.exit(77)
    if not dialog_is_denied():
        sys.exit("FAIL: the sandbox does not stop osascript, so no launcher runs here")
    result = unittest.main(defaultTest={"published": "Published", "here": "Launcher", "guest": "Guest"}[where], exit=False).result
    for test, why in result.skipped:
        print("SKIP: %s: %s" % (test.id().split(".")[-1], why))
    sys.exit(not result.wasSuccessful())
