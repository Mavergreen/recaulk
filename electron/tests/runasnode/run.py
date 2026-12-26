# platform: macOS-only -- runs x86_64 programs on 10.9, with its python 2.7 or any 3
# spec: electron/runtime/node/EHRunAsNode.h -- a converted app's launcher as plain Node, through a stand-in launcher and
#       loader, from a bundle with a space in its name. Each thing that must not happen is shown to happen without the rule
#   usage: run.py PROGRAMS-DIR NODE   (launcher, runtime.dylib, runasnode.137.dylib, prefix/; an ordinary node)
# Left to a disposable guest: closed standard descriptors, which may abort the process.
from __future__ import print_function
import json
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
NODE = None
OPTIONS, INSPECT, RUNS = 1, 2, 4
ALL = OPTIONS | INSPECT | RUNS
LISTENS = "Debugger listening"
FORMER = ["EH_APP_NAME", "EH_APP_PATH", "EH_APP_VERSION", "EH_BUNDLE_PATH", "EH_DEFAULT_UA", "EH_IPC_FD",
          "EH_RESOURCE_PATH"]
# A program that starts itself again, as the app does, with SCRIPT and what ENV adds
AGAIN = """
const r = require('child_process').spawnSync(process.execPath, ['-p', process.env.SCRIPT],
  {env: {...process.env, ...JSON.parse(process.env.ENV)}, encoding: 'utf8'});
process.stdout.write(r.stdout); process.stderr.write(r.stderr); process.exitCode = r.status;
"""


class Base(unittest.TestCase):
    def setUp(self):
        self.dir = os.path.realpath(tempfile.mkdtemp(prefix="runasnode."))
        self.addCleanup(shutil.rmtree, self.dir)
        self.app = self.make_app("Some App")

    def make_app(self, name):
        """A copy, not a link: a program's real path is what it is known by."""
        macos = self.at(name + ".app", "Contents", "MacOS")
        os.makedirs(macos)
        os.mkdir(self.at(name + ".app", "Contents", "Resources"))
        program = os.path.join(macos, name)
        shutil.copy(os.path.join(BIN, "launcher"), program)
        beside = self.at("recaulk-electron")
        if not os.path.isdir(beside):
            os.mkdir(beside)
            for library in ("runtime.dylib", "runasnode.137.dylib"):
                os.symlink(os.path.join(BIN, library), os.path.join(beside, library))
            # The stand-in loader looks beside its real path, so each test has its own
            os.unlink(os.path.join(beside, "runtime.dylib"))
            shutil.copy(os.path.join(BIN, "runtime.dylib"), beside)
            self.settings()
        return program

    def settings(self, fuses=ALL, snapshot=1, electron="44.12.2", chrome="1.2.3.4", resources="Resources"):
        lines = (os.path.join(BIN, "prefix"), fuses, snapshot, electron, chrome, resources)
        self.write("recaulk-electron/settings", "%s\n%d\n%d\n%s\n%s\n%s\n" % lines)

    def at(self, *path):
        return os.path.join(self.dir, *path)

    def write(self, name, text):
        path = self.at(name)
        if not os.path.isdir(os.path.dirname(path)):
            os.makedirs(os.path.dirname(path))
        with open(path, "w") as f:
            f.write(text)
        return path

    def env(self, **more):
        """Nothing of the caller's but this: it may itself have been started by a converted app."""
        env = {"PATH": "/usr/bin:/bin", "HOME": self.dir, "TMPDIR": self.dir, "ELECTRON_RUN_AS_NODE": "1"}
        env.update(more)
        return env

    def start(self, args, program=None, **env):
        return subprocess.Popen([program or self.app] + args, env=self.env(**env), stdin=subprocess.PIPE,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)

    def run_it(self, args, program=None, stdin="", **env):
        p = self.start(args, program, **env)
        out, err = p.communicate(stdin)
        return p.returncode, out, err

    def ends(self, args, seconds, listens=False, **env):
        """(status, out, err) within SECONDS. The status is None if it was still running and was killed. LISTENS: allow it
        a second more from when it listens, and no longer."""
        with open(self.at("out"), "w") as out, open(self.at("err"), "w") as err, open(os.devnull) as none:
            p = subprocess.Popen([self.app] + args, env=self.env(**env), stdin=none, stdout=out, stderr=err)
        deadline = time.time() + seconds
        while p.poll() is None and time.time() < deadline:
            if listens and LISTENS in self.read("err"):
                deadline, listens = time.time() + 1, False
            time.sleep(0.05)
        status = p.poll()
        if status is None:
            p.kill()
            p.wait()
        return status, self.read("out"), self.read("err")

    def said(self, args, **more):
        """What a run that must succeed quietly wrote."""
        status, out, err = self.run_it(args, **more)
        self.assertEqual((status, err), (0, ""), out)
        return out.strip()

    def again(self, script, more, **env):
        """SCRIPT's value, and what was on stderr, in a child that the app itself started with MORE set."""
        return self.run_it(["-e", AGAIN], SCRIPT=script, ENV=json.dumps(more), **env)

    def wait_for(self, what, seconds=20):
        deadline = time.time() + seconds
        while time.time() < deadline:
            value = what()
            if value:
                return value
            time.sleep(0.05)
        self.fail("nothing after %d s" % seconds)

    def read(self, name):
        try:
            with open(self.at(name)) as f:
                return f.read()
        except IOError:
            return ""


class PlainNode(Base):
    """What the plan measured by hand as M12."""

    def test_without_the_variable_it_is_the_app(self):
        env = self.env()
        for value in (None, ""):
            env.pop("ELECTRON_RUN_AS_NODE", None)
            if value is not None:
                env["ELECTRON_RUN_AS_NODE"] = value
            self.assertEqual(subprocess.check_output([self.app, "-p", "1"], env=env), b"the app\n")

    def test_print_with_an_option_before(self):
        self.assertEqual(self.said(["--disable-warning=DEP0040", "-p", "6 * 7"]), "42")

    def test_eval(self):
        self.assertEqual(self.said(["-e", "console.log(process.argv.length, process.execArgv.join())", "x"]),
                         "2 -e,console.log(process.argv.length, process.execArgv.join())")

    def test_script_and_its_arguments(self):
        script = self.write("dir with space/main.js", "console.log(JSON.stringify(process.argv.slice(1)))")
        self.assertEqual(json.loads(self.said([script, "a b", "--inspect"])), [script, "a b", "--inspect"])

    def test_es_module(self):
        script = self.write("main.mjs", "import {fork} from 'node:child_process';\n"
                            "await new Promise(r => setTimeout(r, 5));\n"
                            "console.log(fork === process.getBuiltinModule('child_process').fork, fork.length);")
        self.assertEqual(self.said([script]), "true 3")

    def test_stdin(self):
        self.assertEqual(self.said(["-"], stdin="console.log(__filename)"), "[stdin]")
        self.assertEqual(self.said([], stdin="console.log(2 + 2)"), "4")

    def test_it_is_the_launcher(self):
        said = json.loads(self.said(["-p", "JSON.stringify([process.execPath, process.argv0, process.argv[0], "
                                     "process.helperExecPath, process.versions.modules])"]))
        self.assertEqual(said, [self.app] * 4 + ["137"])

    def test_statuses(self):
        for args, status in ((["-e", "0"], 0), (["-e", "process.exit(7)"], 7), (["-e", "process.exitCode = 5"], 5),
                             (["-e", "throw 1"], 1), (["--no-such-option"], 9), (["--version"], 0)):
            self.assertEqual(self.run_it(args)[0], status, args)

    def test_signal(self):
        line = "\"$0\" -e 'process.kill(process.pid, \"SIGTERM\"); setTimeout(() => {}, 20000)'"
        self.assertEqual(subprocess.call(["/bin/sh", "-c", line + "; exit $?", self.app], env=self.env()), 143)
        self.assertEqual(self.said(["-e", "process.on('SIGTERM', () => { console.log('caught'); clearTimeout(t); });"
                                    "const t = setTimeout(() => {}, 20000); process.kill(process.pid, 'SIGTERM')"]),
                         "caught")

    def test_fork_with_messages_and_a_grandchild(self):
        script = self.write("tree.js", """
const {fork} = require('child_process');
const depth = +process.argv[2];
if (depth === 2) process.send([process.execPath, process.env.ELECTRON_RUN_AS_NODE, process.env.MARK]);
else fork(__filename, [depth + 1], {env: depth ? undefined : {MARK: 'x'}}).on('message', (m) => {
  if (depth) process.send(m); else console.log(JSON.stringify(m));
});
""")
        self.assertEqual(json.loads(self.said([script, "0"])), [self.app, "1", "x"])

    def test_detached_child_outlives_its_parent(self):
        done = self.at("done")
        child = "setTimeout(() => require('fs').writeFileSync(%s, String(process.ppid)), 1500)" % json.dumps(done)
        self.said(["-e", "require('child_process').spawn(process.execPath, ['-e', %s], "
                   "{detached: true, stdio: 'ignore'}).unref()" % json.dumps(child)])
        self.assertEqual(self.read("done"), "")
        self.assertEqual(self.wait_for(lambda: self.read("done")), "1")

    def test_through_shells(self):
        line = "'%s' -p '6 * 7'" % self.app
        for shell in (["/bin/sh", "-l", "-c"], ["/bin/zsh", "-i", "-l", "-c"], ["/bin/tcsh", "-c"]):
            p = subprocess.Popen(shell + [line], env=self.env(), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                 stderr=subprocess.PIPE, preexec_fn=os.setsid)
            self.assertEqual(p.communicate()[0].split()[-1:], [b"42"], shell)
            self.assertEqual(p.returncode, 0, shell)

    def test_worker_forks_too(self):
        child = self.write("child.js", "process.send(process.env.ELECTRON_RUN_AS_NODE)")
        script = self.write("worker.js", """
const {Worker, isMainThread} = require('worker_threads');
if (isMainThread) new Worker(__filename);
else require('child_process').fork(%s, {env: {}}).on('message', (m) => console.log(m, process.helperExecPath));
""" % json.dumps(child))
        self.assertEqual(self.said([script]), "1 " + self.app)

    def test_loop_reports_idle_time(self):
        self.assertEqual(self.said(["-e", "setTimeout(() => console.log("
                                    "performance.eventLoopUtilization().idle > 0), 50)"]), "true")

    def test_script_in_a_directory_named_app_asar(self):
        self.write("app.asar/other.js", "module.exports = require('fs').readdirSync(__dirname).sort().join()")
        script = self.write("app.asar/main.js", "console.log(require('./other'))")
        self.assertEqual(self.said([script]), "main.js,other.js")

    def test_node_path(self):
        self.write("modules/some-module/index.js", "module.exports = 'found'")
        look = "try { require('some-module') } catch (e) { e.code }"
        self.assertEqual(self.said(["-p", look]), "MODULE_NOT_FOUND")
        self.assertEqual(self.said(["-p", look], NODE_PATH=self.at("modules")), "found")


class PlainNodeWithoutInspector(PlainNode):
    def setUp(self):
        PlainNode.setUp(self)
        self.settings(ALL & ~INSPECT)


class Snapshot(Base):
    def look(self, args):
        status, out, err = self.run_it(args + ["-p", "[1].concat(require('crypto').randomBytes(2).length).join()"],
                                       NODE_DEBUG_NATIVE="SNAPSHOT_SERDES")
        self.assertEqual((status, out), (0, "1,2\n"), err)
        self.err = err
        return "SnapshotData::FromBlob() read" in err

    def test_starts_from_it_and_without_it(self):
        self.assertTrue(self.look([]))
        self.assertFalse(self.look(["--no-node-snapshot"]))
        self.settings(snapshot=0)
        self.assertFalse(self.look([]))
        self.assertNotIn("startup snapshot", self.err)

    # spec: electron/runtime/node/EHNodeSnapshot.h -- tests/electron/node-host.sh has every way to be refused. The first two
    #       here are of a snapshot that Node could read, and only once they are refused is there one that it could not
    def test_never_shows_node_what_its_record_does_not_vouch_for(self):
        blob = os.path.join(BIN, "prefix", "lib", "node", "startup.blob")
        record = blob + ".record"
        for path in (blob, record):
            shutil.copy(path, self.at(os.path.basename(path)))
            self.addCleanup(shutil.copy, self.at(os.path.basename(path)), path)

        def refused(why):
            self.look([])
            self.assertNotIn("SnapshotData::", self.err)
            self.assertIn("starting without Node's startup snapshot: " + why, self.err)
            self.assertEqual(self.said(["-p", "1"]), "1")      # and says nothing to who didn't ask

        os.unlink(record)
        refused("it has no record")
        with open(self.at("startup.blob.record")) as f:
            text = f.read()
        with open(record, "w") as f:
            f.write(text.replace("-mavericks.", "-mavericks.9"))
        refused("its record is of another release")
        shutil.copy(self.at("startup.blob.record"), record)
        self.assertTrue(self.look([]))
        with open(blob, "r+b") as f:
            f.seek(5)
            f.write(b"\xff" * 8)       # the length of the first string in it
        refused("its SHA-256 is not")


class RefusedOptions(Base):
    def test_electrons_five(self):
        for option in ("--openssl-config=" + self.at("none"), "--use-openssl-ca", "--use-bundled-ca", "--enable-fips",
                       "--force-fips", "--use_openssl_ca"):
            status, out, err = self.run_it([option, "-p", "1"])
            self.assertEqual((status, out), (9, ""), option)
            self.assertIn(option.split("=")[0].replace("_", "-") + " is not supported", err)
        # The nearest that Node knows and Electron doesn't refuse
        self.assertEqual(self.said(["--use-system-ca", "-p", "1"]), "1")

    def inspects(self, args, **env):
        status, out, err = self.run_it(args, **env)
        return status, out, "Debugger listening" in err

    def test_inspect(self):
        script = self.write("main.js", "console.log('ran')")
        for way in (["--inspect=0"], ["--inspect_port=0", "--inspect"]):
            self.settings(ALL)
            self.assertEqual(self.inspects(way + [script]), (0, "ran\n", True), way)
            self.settings(ALL & ~INSPECT)
            self.assertEqual(self.inspects(way + [script]), (9, "", False), way)
        self.assertEqual(self.inspects([script, "--inspect=0"]), (0, "ran\n", False))
        self.assertEqual(self.inspects(["-p", "1"]), (0, "1\n", False))

    def test_inspect_from_a_file(self):
        """With the fuse off such a file isn't read at all. With it on, two of the three wait for a debugger."""
        script = self.write("main.js", "console.log('ran')")
        for option, ended in (("inspect", (0, "ran\n")), ("inspect-wait", (None, "")), ("inspect-brk", (None, ""))):
            dotenv = self.write("env", "NODE_OPTIONS=--%s=0\n" % option)
            config = self.write("node.json", json.dumps({"nodeOptions": {option: True, "inspect-port": 0}}))
            for way in ("--env-file=" + dotenv, "--env-file-if-exists=" + dotenv,
                        "--config-file=" + config, "--experimental-config-file=" + config):
                self.settings(ALL)
                status, out, err = self.ends([way, script], 20, listens=True)
                self.assertEqual((status, out, LISTENS in err), ended + (True,), (way, option, err))
                self.settings(ALL & ~INSPECT)
                status, out, err = self.ends([way, script], 5)
                self.assertEqual((status, out, LISTENS in err), (9, "", False), (way, option, err))
                self.assertIn(way.split("=")[0].replace("_", "-") + " is not supported: this app turns", err)

    def test_the_inspectors_other_options_from_a_file(self):
        dotenv = self.write("env", "NODE_OPTIONS=--inspect-port=0 --inspect-publish-uid=stderr,http\n")
        self.assertIn("ws://", self.signalled(["--env-file=" + dotenv]))
        self.settings(ALL & ~INSPECT)
        self.assertEqual(self.ends(["--env-file=" + dotenv, "-p", "1"], 5)[:2], (9, ""))
        self.assertEqual(self.ends(["--env_file=" + dotenv, "-p", "1"], 5)[:2], (9, ""))

    def test_where_node_looks_for_env_file(self):
        """Anywhere before "--", among the program's own arguments too."""
        dotenv = self.write("env", "NODE_OPTIONS=--inspect=0\n")
        script = self.write("main.js", "console.log('ran')")
        env = "--env-file=" + dotenv
        for args, reads in (([env, script], True), (["--env-file", dotenv, script], True), ([script, env], True),
                            ([script, "--env-file-if-exists", dotenv], True),
                            (["--", script, env], False),
                            ([script, "--", env], False), ([script, "--env-files=" + dotenv], False)):
            self.settings(ALL)
            self.assertEqual(LISTENS in self.ends(args, 20, listens=True)[2], reads, args)
            self.settings(ALL & ~INSPECT)
            status, out, err = self.ends(args, 5)
            self.assertEqual((status, out, LISTENS in err), (9, "", False) if reads else (0, "ran\n", False), (args, err))

    def test_the_programs_name_is_an_option(self):
        """Whoever starts the app chooses its name, argv[0], and Node looks for --env-file there too."""
        script = self.write("main.js", "console.log('ran')")
        dotenv = self.write("env", "NODE_OPTIONS=--inspect=0\n")
        config = self.write("node.json", json.dumps({"nodeOptions": {"inspect": True, "inspect-port": 0}}))

        def named(name, *args):
            p = subprocess.Popen([name] + list(args), executable=self.app, env=self.env(), stdin=subprocess.PIPE,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
            out, err = p.communicate("")
            return p.returncode, out, LISTENS in err
        for argv, reads in ((["--env-file=" + dotenv, script], True), (["--env-file-if-exists=" + dotenv, script], True),
                            (["--config-file=" + config, script], False),
                            (["--experimental-config-file=" + config, script], False),
                            (["--inspect=0", script], False), (["--", script], False)):
            self.settings(ALL)
            self.assertEqual(named(*argv), (0, "ran\n", reads), argv)
            self.settings(ALL & ~INSPECT)
            self.assertEqual(named(*argv), (9, "", False) if reads else (0, "ran\n", False), argv)
        self.assertEqual(named("--use-bundled-ca", script), (9, "", False))
        self.assertEqual(named("--use-system-ca", script), (0, "ran\n", False))

    def test_the_default_configuration_file(self):
        self.write("node.config.json", json.dumps({"nodeOptions": {"inspect": True, "inspect-port": 0}}))
        self.settings(ALL & ~INSPECT)
        before = os.getcwd()
        self.addCleanup(os.chdir, before)
        os.chdir(self.dir)
        self.assertEqual(self.ends(["-p", "1"], 5), (0, "1\n", ""))
        self.assertEqual(self.ends(["--experimental-default-config-file", "-p", "1"], 5)[:2], (9, ""))
        self.settings(ALL)
        self.assertIn(LISTENS, self.ends(["--experimental-default-config-file", "-p", "1"], 20)[2])

    def test_a_program_may_open_its_own(self):
        """As in Electron, which leaves the module alone."""
        self.settings(ALL & ~INSPECT)
        status, out, err = self.ends(["-e", "const i = require('inspector'), s = new i.Session(); s.connect(); i.open(0); "
                                      "console.log(typeof i.url()); i.close()"], 5)
        self.assertEqual((status, out, LISTENS in err), (0, "string\n", True), err)

    def test_a_worker_with_the_option(self):
        """It is reached through the main thread's inspector, and listens nowhere itself."""
        script = self.write("main.js", """
const {Worker, isMainThread} = require('worker_threads');
if (isMainThread) new Worker(__filename, {execArgv: ['--inspect=0'], env: {NODE_OPTIONS: '--inspect=0'}});
else console.log('ran');
""")
        self.settings(ALL & ~INSPECT)
        self.assertEqual(self.ends([script], 5), (0, "ran\n", ""))

    def test_inspect_from_node_options(self):
        more = {"NODE_OPTIONS": "--no-warnings \"--inspect=0\""}
        status, out, err = self.again("7", more)
        self.assertEqual((status, out), (0, "7\n"))
        self.assertIn("Debugger listening", err)
        self.settings(ALL & ~INSPECT)
        status, out, err = self.again("7", more)
        self.assertEqual((status, out), (9, ""))
        self.assertNotIn("Debugger listening", err)
        self.assertEqual(self.again("7", {"NODE_OPTIONS": "--no-warnings"}), (0, "7\n", ""))

    def signalled(self, args):
        """What stderr had once SIGUSR1 had come, and whether the program went on."""
        p = self.start(args + ["-e", "console.log('up'); process.stdin.on('data', () => { console.log('on'); "
                               "process.exit(0); })"])
        self.assertEqual(p.stdout.readline(), "up\n")
        os.kill(p.pid, signal.SIGUSR1)
        time.sleep(1)
        out, err = p.communicate("x")
        self.assertEqual((p.returncode, out), (0, "on\n"), err)
        return err

    def test_sigusr1(self):
        self.assertIn("Debugger listening", self.signalled(["--inspect-port=0"]))
        self.settings(ALL & ~INSPECT)
        self.assertEqual(self.signalled([]), "")

    def test_sigusr1_is_not_blocked_in_a_child(self):
        self.settings(ALL & ~INSPECT)
        for more in ("{}", "{cwd: '/'}", "{detached: true}"):
            self.assertEqual(self.said(["-p", "require('child_process').spawnSync('/bin/sh', "
                                        "['-c', 'kill -USR1 $$; echo alive'], %s).signal" % more]), "SIGUSR1", more)


class Environment(Base):
    SIZE = "[require('http').maxHeaderSize, process.env.NODE_OPTIONS, process.env.NODE_REPL_EXTERNAL_MODULE].join()"
    MORE = {"NODE_OPTIONS": "--max-http-header-size=4321", "NODE_REPL_EXTERNAL_MODULE": "none"}

    def test_node_options_from_the_same_app(self):
        self.assertEqual(self.again(self.SIZE, self.MORE), (0, "4321,--max-http-header-size=4321,none\n", ""))
        self.settings(ALL & ~OPTIONS)
        self.assertEqual(self.again(self.SIZE, self.MORE), (0, "16384,,none\n", ""))

    def test_node_options_from_another_program(self):
        for fuses in (ALL, ALL & ~OPTIONS):
            self.settings(fuses)
            status, out, err = self.run_it(["-p", self.SIZE], **self.MORE)
            self.assertEqual((status, out), (0, "16384,,\n"))
            self.assertEqual(len(err.splitlines()), 1, err)
            self.assertIn("NODE_OPTIONS and NODE_REPL_EXTERNAL_MODULE are ignored", err)
        # An ordinary node takes it, so the variable is a good one
        out = subprocess.check_output([NODE, "-p", self.SIZE], env=self.env(NODE_OPTIONS=self.MORE["NODE_OPTIONS"]))
        self.assertTrue(out.startswith(b"4321,"), out)

    def test_node_options_from_another_converted_app(self):
        other = self.make_app("Other App")
        status, out, _ = self.run_it(["-e", AGAIN.replace("process.execPath", json.dumps(other))],
                                     SCRIPT=self.SIZE, ENV=json.dumps(self.MORE))
        self.assertEqual((status, out), (0, "16384,,\n"))

    def test_extra_ca_certs(self):
        look = "String(process.env.NODE_EXTRA_CA_CERTS)"
        value = os.path.join(self.dir, "none.pem")
        self.assertEqual(self.run_it(["-p", look], NODE_EXTRA_CA_CERTS=value)[1], value + "\n")
        self.settings(ALL & ~OPTIONS)
        self.assertEqual(self.said(["-p", look], NODE_EXTRA_CA_CERTS=value), "undefined")

    def test_former_variables_are_gone_from_a_grandchild(self):
        shim = "/x/Some App.app/Contents/Resources/libobjcShim.dylib"
        stub = "/x/Some App.app/Contents/Resources/preload/stub.dylib"
        own = os.path.join(BIN, "own.dylib")
        env = dict((name, "x") for name in FORMER)
        env.update(EH_OTHER="kept", SSL_CERT_FILE="/x/cert.pem")
        look = "JSON.stringify(process.env)"
        script = "require('child_process').execFileSync(process.execPath, ['-p', %s], {encoding: 'utf8'})" % json.dumps(look)
        said = json.loads(self.said(["-p", script], **env))
        self.assertEqual(sorted(k for k in said if k.startswith("EH_")), ["EH_OTHER"])
        self.assertEqual(said["SSL_CERT_FILE"], "/x/cert.pem")
        self.assertEqual(json.loads(self.said(["-p", look], **env)).get("EH_APP_NAME"), None)
        # dyld insists on a file for each entry, so these exist
        for name in (shim, stub):
            path = self.at(name[3:])
            if not os.path.isdir(os.path.dirname(path)):
                os.makedirs(os.path.dirname(path))
            shutil.copy(own, path)
        shim, stub = self.at(shim[3:]), self.at(stub[3:])
        for given, kept in (([shim, own, stub], own), ([own], own), ([shim, stub], None)):
            said = json.loads(self.said(["-p", look], DYLD_INSERT_LIBRARIES=":".join(given)))
            self.assertEqual(said.get("DYLD_INSERT_LIBRARIES"), kept)

    def test_openssl_conf(self):
        """A harmless setting: which group a TLS handshake uses."""
        conf = self.write("openssl.cnf", "nodejs_conf = n\n[n]\nssl_conf = s\n[s]\nsystem_default = d\n[d]\nGroups = P-384\n")
        script = self.write("group.js", """
const tls = require('tls'), psk = Buffer.alloc(16, 1);
const both = {ciphers: 'ECDHE-PSK-AES128-CBC-SHA256', maxVersion: 'TLSv1.2'};
const server = tls.createServer({...both, pskCallback: () => psk}).listen(0, '127.0.0.1', () => {
  const c = tls.connect({...both, port: server.address().port, host: '127.0.0.1', checkServerIdentity() {},
    pskCallback: () => ({psk, identity: 'x'})}, () => {
    console.log(c.getEphemeralKeyInfo().name, process.env.OPENSSL_CONF);
    c.destroy(); server.close();
  });
});
""")
        plain = subprocess.check_output([NODE, script], env=self.env(OPENSSL_CONF=conf), universal_newlines=True)
        self.assertEqual(plain, "secp384r1 %s\n" % conf)
        name, kept = self.said([script], OPENSSL_CONF=conf).split()
        self.assertNotEqual(name, "secp384r1")
        self.assertEqual(kept, conf)
        child = "require('child_process').execFileSync('/bin/sh', ['-c', 'echo $OPENSSL_CONF'], {encoding: 'utf8'})"
        self.assertEqual(self.said(["-p", child], OPENSSL_CONF=conf), conf)
        self.assertEqual(self.said(["-p", "'OPENSSL_CONF' in process.env"]), "false")


class App(Base):
    """What Electron's Node knows of the app."""
    LOOK = ("JSON.stringify([process.versions.electron, process.versions.chrome, 'chrome' in process.versions, "
            "process.resourcesPath])")

    def test_versions_and_resources(self):
        resources = self.at("Some App.app", "Contents", "Resources")
        self.assertEqual(json.loads(self.said(["-p", self.LOOK])), ["44.12.2", "1.2.3.4", True, resources])
        change = "process.versions.electron = process.versions.chrome = process.resourcesPath = 'x'; "
        self.assertEqual(json.loads(self.said(["-p", change + self.LOOK])), ["44.12.2", "1.2.3.4", True, resources])
        worker = ("new (require('worker_threads').Worker)(%s, {eval: true}); 0"
                  % json.dumps("console.log(%s)" % self.LOOK))
        self.assertEqual(json.loads(self.said(["-e", worker])), ["44.12.2", "1.2.3.4", True, resources])
        self.settings(chrome="-")
        self.assertEqual(json.loads(self.said(["-p", self.LOOK])), ["44.12.2", None, False, resources])

    def test_shadow_realm(self):
        self.assertEqual(self.ends(["--experimental-shadow-realm", "-p", "new ShadowRealm().evaluate('40 + 2')"], 5),
                         (0, "42\n", ""))

    def test_modules_outside_the_app(self):
        """Code in the app finds none of them; other code finds what it would in Node."""
        look = ("console.log(['in-app', 'in-resources', 'in-contents', 'beside'].filter("
                "(m) => { try { return require(m); } catch (e) { if (e.code !== 'MODULE_NOT_FOUND') throw e; } }).join())")
        contents = "Some App.app/Contents/"
        for where, name in ((contents + "Resources/app", "in-app"), (contents + "Resources", "in-resources"),
                            (contents[:-1], "in-contents"), (".", "beside")):
            self.write(where + "/node_modules/%s/index.js" % name, "module.exports = true")
        inside = self.write(contents + "Resources/app/main.js", look)
        self.assertEqual(self.said([inside]), "in-app,in-resources")
        out = subprocess.check_output([NODE, inside], env=self.env(), universal_newlines=True)
        self.assertEqual(out, "in-app,in-resources,in-contents,beside\n")
        for outside in (contents + "Resources-too/main.js", contents + "main.js"):
            self.assertEqual(self.said([self.write(outside, look)]), "in-contents,beside")


class Fork(Base):
    def test_node_reports_wrong_arguments(self):
        look = "try { require('child_process').fork(%s) } catch (e) { e.code }"
        for arguments in ("7", "'x', 'y'", "'x', [], 7"):
            self.assertEqual(self.said(["-p", look % arguments]), "ERR_INVALID_ARG_TYPE", arguments)

    def test_the_callers_options_are_left_alone(self):
        child = self.write("child.js", "")
        self.assertEqual(self.said(["-p", "const o = {env: {A: '1'}}; require('child_process').fork(%s, o); "
                                    "JSON.stringify(o)" % json.dumps(child)]), '{"env":{"A":"1"}}')


class NothingThatDraws(Base):
    IMAGES = "process.report.getReport().sharedObjects"
    DRAWS = re.compile(r"/(AppKit|WebKit|ApplicationServices|HIToolbox|LaunchServices)$")

    def images(self, script):
        return json.loads(self.said(["-p", script + "; JSON.stringify(%s)" % self.IMAGES]))

    def test_no_drawing_image(self):
        found = self.images("process.title = 'Some Supervisor'; require('crypto'); require('os').cpus()")
        self.assertTrue([i for i in found if i.endswith("/libnode.137.dylib")], found)
        self.assertEqual([i for i in found if self.DRAWS.search(i)], [])

    def test_title_changes_nothing(self):
        script = ("process.title = 'Some Supervisor'; "
                  "require('child_process').execFileSync('/bin/ps', ['-o', 'command=', '-p', process.pid], "
                  "{encoding: 'utf8'})")
        self.assertTrue(self.said(["-p", script]).startswith(self.app))
        out = subprocess.check_output([NODE, "-p", script], env=self.env(), universal_newlines=True)
        self.assertEqual(out.strip(), "Some Supervisor")
        # The same look sees it where it is
        out = subprocess.check_output([NODE, "-p", "process.title = 'Some Supervisor'; JSON.stringify(%s)" % self.IMAGES],
                                      env=self.env(), universal_newlines=True)
        self.assertTrue([i for i in json.loads(out) if self.DRAWS.search(i)])


class Refusals(Base):
    def refused(self, reason):
        status, out, err = self.run_it(["-p", "1"])
        self.assertEqual((status, out, len(err.splitlines())), (78, "", 1), err)
        self.assertIn(reason, err)

    def test_fuse_off(self):
        for fuses in (0, OPTIONS | INSPECT, 8, 8 | OPTIONS | INSPECT):
            self.settings(fuses)
            self.refused("RunAsNode fuse")
        self.settings(RUNS)
        self.assertEqual(self.said(["-p", "1"]), "1")

    def test_settings_left_out(self):
        self.settings(electron="-")
        self.refused("Electron version")
        tool = self.write("Some App.app/Contents/tool", "")
        os.chmod(tool, 0o755)
        for resources in ("-", "None", "tool"):
            self.settings(resources=resources)
            self.refused("the app's resources")

    def test_another_libnode(self):
        env = {"DYLD_LIBRARY_PATH": os.path.join(BIN, "other-node")}
        status, out, err = self.run_it(["-p", "1"], **env)
        self.assertEqual((status, out, len(err.splitlines())), (78, "", 1), err)
        self.assertIn("other-node/libnode.137.dylib is loaded", err)


if __name__ == "__main__":
    BIN, NODE = os.path.realpath(sys.argv[1]), sys.argv[2]
    unittest.main(argv=[sys.argv[0]] + sys.argv[3:], verbosity=2)
