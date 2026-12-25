# platform: macOS-only -- runs x86_64 programs on 10.9, with its python 2.7 or any 3
# spec: electron/runtime/node/EHRunAsNode.h -- a converted app's launcher as plain Node, through a stand-in launcher and
#       loader, from a bundle with a space in its name. Each thing that must not happen is shown to happen without the rule
#   usage: run.py PROGRAMS-DIR NODE   (launcher, runtime.dylib, runasnode.137.dylib, prefix/; an ordinary node)
# Left to a disposable guest: closed standard descriptors, and a damaged snapshot. Either may abort the process.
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
OPTIONS, INSPECT, FORKS = 1, 2, 4
ALL = OPTIONS | INSPECT | FORKS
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

    def settings(self, fuses=ALL, snapshot=1):
        self.write("recaulk-electron/settings", "%s\n%d\n%d\n" % (os.path.join(BIN, "prefix"), fuses, snapshot))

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


class Snapshot(Base):
    def look(self, args):
        status, out, err = self.run_it(args + ["-p", "[1].concat(require('crypto').randomBytes(2).length).join()"],
                                       NODE_DEBUG_NATIVE="SNAPSHOT_SERDES")
        self.assertEqual((status, out), (0, "1,2\n"), err)
        return "SnapshotData::FromBlob() read" in err

    def test_starts_from_it_and_without_it(self):
        self.assertTrue(self.look([]))
        self.assertFalse(self.look(["--no-node-snapshot"]))
        self.settings(snapshot=0)
        self.assertFalse(self.look([]))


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
        dotenv = self.write("env", "NODE_OPTIONS=--inspect=0\n")
        ways = [["--inspect=0"], ["--inspect_port=0", "--inspect"]]
        for way in ways + [["--env-file=" + dotenv]]:
            self.settings(ALL)
            self.assertEqual(self.inspects(way + [script]), (0, "ran\n", True), way)
            self.settings(ALL & ~INSPECT)
            status, out, listened = self.inspects(way + [script])
            self.assertEqual((status, out), (9, ""), way)
            # From a file it is found out only once it listens
            self.assertEqual(listened, way not in ways, way)
        self.assertEqual(self.inspects([script, "--inspect=0"]), (0, "ran\n", False))
        self.assertEqual(self.inspects(["-p", "1"]), (0, "1\n", False))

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


class Fork(Base):
    def test_fuse_off(self):
        child = self.write("child.js", "")
        look = "try { require('child_process').fork(%s); 'forked' } catch (e) { e.message }" % json.dumps(child)
        self.assertEqual(self.said(["-p", look]), "forked")
        self.settings(ALL & ~FORKS)
        self.assertIn("runAsNode fuse is disabled", self.said(["-p", look]))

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
    def test_another_libnode(self):
        env = {"DYLD_LIBRARY_PATH": os.path.join(BIN, "other-node")}
        status, out, err = self.run_it(["-p", "1"], **env)
        self.assertEqual((status, out, len(err.splitlines())), (78, "", 1), err)
        self.assertIn("other-node/libnode.137.dylib is loaded", err)


if __name__ == "__main__":
    BIN, NODE = os.path.realpath(sys.argv[1]), sys.argv[2]
    unittest.main(argv=[sys.argv[0]] + sys.argv[3:], verbosity=2)
