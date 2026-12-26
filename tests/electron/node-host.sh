#!/bin/sh
# platform: host-agnostic -- builds on any host, runs on 10.9
# spec: electron/runtime/node/EHNodeHost.h -- Node shares the main thread with the run loop, its values and errors cross
#       as the header says, and of what reaches a process from outside, only what EHNodeFilter.c and
#       EHNodeArguments.c let through reaches Node
#   usage: sh tests/electron/node-host.sh [CASE...]
#          NODE24_DIR, when set, is where build/fetch-node24.sh puts its trees, and they are kept
#   A case is a file of node_host/ run in a process of its own. Its first comment lines say what must come of it:
#     status: N            the exit status; 0 if not said
#     stdout: LINE         all of stdout, if said at all
#     stderr: TEXT         stderr holds it
#     seconds: MIN MAX     how long the process took; ending: MIN MAX, how much of that came after Node began to end
#     arguments: ...       the app's arguments; repeat: N, how often it runs
#     guest: WHY           runs in the disposable 10.9 guest only, and says so elsewhere
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/../.."
. build/msc.sh
R=electron/runtime/node
U=electron/tests/unit
fail=0
count=0
left=0
GUEST=/usr/local/sbin/guest-macosx-shutdown   # only mavericks-vm's disposable guest has it
bad() { echo "FAIL: $*"; fail=1; }
skip() { echo "NOT RUN: $*"; left=$((left + 1)); }
D="$(mktemp -d "${TMPDIR:-/tmp}/node-host.XXXXXX")"
D="$(cd "$D" && pwd -P)"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
PY="$(command -v python3 || echo /usr/bin/python)"

N="${NODE24_DIR:-$D/dist}"
sh build/fetch-node24.sh "$N" > /dev/null
N="$(cd "$N" && pwd -P)/node24"
env="$(sh "$SHIPYARD_SCRIPTS/cc-env.sh" --sh --arch x86_64 "$PWD/components/clang22")"
eval "$env"
CL="$(dirname "$CC")"

# spec: electron/runtime/loader/EHNodeFacts.h -- as the core will be: compiled with what embedding.json says, on libcxx22's libc++, which libnode uses
flags="$("$PY" -c 'import json, sys
e = json.load(open(sys.argv[1]))
print(" ".join(["-D" + d for d in e["defines"]] + e["cxxflags"]))' "$N/share/node/embedding.json")"
# platform: --no-default-config, or clang22's clang.cfg adds Recaulk's archives and a libc++ of its own to the link
apple="--no-default-config --target=x86_64-apple-macos10.9 -isysroot $SDKROOT -O1 -Wall -Wextra -Wno-unused-parameter -Werror"
lld="-fuse-ld=lld --ld-path=$CL/ld64.lld"
cxx="$(dirname "$N")/libcxx22"
[ -f "$cxx/lib/libc++.1.dylib" ] || { echo "FAIL: no libc++.1.dylib in $cxx/lib"; exit 1; }
# shellcheck disable=SC2086
build() {
  "$CXX" $apple $flags -nostdinc++ -isystem "$CXX_HEADERS" -isystem "$N/include/node" -c "$R/EHNodeHost.cc" -o "$D/host.o" &&
  "$CC" $apple -std=c99 -c "$R/EHNodeFilter.c" -o "$D/filter.o" &&
  "$CC" $apple -std=c99 -c "$R/EHNodeArguments.c" -o "$D/arguments.o" &&
  "$CC" $apple -I"$R" -c "$U/node_host.m" -o "$D/main.o" &&
  "$CC" $apple -I"$R" -c "$U/node_filter.m" -o "$D/filter-main.o" &&
  "$CC" $apple $lld "$D/filter-main.o" "$D/filter.o" "$D/arguments.o" -framework Foundation -o "$D/node_filter" &&
  "$CXX" $apple $lld -nostdlib++ "$D/main.o" "$D/host.o" "$D/filter.o" "$D/arguments.o" "$N/lib/libnode.137.dylib" "$cxx/lib/libc++.1.dylib" \
    -framework Foundation -Wl,-rpath,"$N/lib" -Wl,-rpath,/usr/local/mavergreen/libcxx22/lib -o "$D/node_host"
}
CXX_HEADERS="$(cd "$CL/.." && pwd -P)/include/c++/v1"
build || { echo "FAIL: the host does not build"; exit 1; }
echo "ok: builds with embedding.json's flags: $flags"
release="$(uname -r)"
if [ "$(uname -s)" != Darwin ] || [ "${release%%.*}" != 13 ]; then
  echo "node-host: built; the cases run on 10.9 only"
  exit 0
fi

said() { sed -n "s,^// $2: ,,p" "$1"; }
mkfifo "$D/fifo"
one() {   # CASE-FILE: runs it once
  case_file="$1"
  want="$(said "$case_file" status)"; limits="$(said "$case_file" seconds)"
  from="$("$PY" -c 'import time; print(time.time())')"
  rc=0
  # shellcheck disable=SC2046
  env EH_CASE="$case_file" EH_FIFO="$D/fifo" perl -e 'alarm 40; exec @ARGV' "$D/node_host" $(said "$case_file" arguments) \
    < /dev/null > "$D/out" 2> "$D/err" || rc=$?
  why=""
  to="$("$PY" -c 'import time; print(time.time())')"; endings="$(said "$case_file" ending)"
  [ "$rc" = "${want:-0}" ] || why="exit $rc, not ${want:-0}"
  if grep -q '^// stdout: ' "$case_file"; then
    said "$case_file" stdout > "$D/want"
    cmp -s "$D/want" "$D/out" || why="$why; stdout is not what it says"
  fi
  said "$case_file" stderr > "$D/want"
  while read -r text; do grep -qF -- "$text" "$D/err" || why="$why; stderr lacks: $text"; done < "$D/want"
  if [ -n "$endings" ]; then from="$(sed -n 's/^ending at //p' "$D/err")"; limits="$endings"; fi
  if [ -n "$limits" ]; then
    why="$why$("$PY" -c 'import sys
took = float(sys.argv[2]) - float(sys.argv[1] or 0); low, high = map(float, sys.argv[3:])
print("" if low <= took <= high else "; took %.2f s" % took)' "$from" "$to" $limits)"
  fi
  if grep -q '^failed: ' "$D/out"; then why="$why; a check failed"; fi
  [ -z "$why" ]
}
for case_file in "$PWD/$U"/node_host/*.js; do   # each also fails if uv_run was ever entered twice
  name="$(basename "$case_file" .js)"
  case "$name" in prelude|make-snapshot|outside|snapshot_*) continue ;; esac
  [ $# = 0 ] || case " $* " in *" $name "*) ;; *) continue ;; esac
  count=$((count + 1))
  if grep -q '^// guest: ' "$case_file" && [ ! -x "$GUEST" ]; then
    skip "$name, outside the disposable guest: $(said "$case_file" guest)"
    continue
  fi
  times="$(said "$case_file" repeat)"; done=0; why=""
  while [ "$done" -lt "${times:-1}" ]; do one "$case_file" || break; done=$((done + 1)); done
  if [ -z "$why" ]; then echo "ok: $name${times:+ ($times of $times)}"
  else bad "$name${times:+ (run $((done + 1)) of $times)}: $why"; sed 's/^/    /' "$D/out"; sed 's/^/    ! /' "$D/err" | head -20; fi
done

# spec: electron/tests/unit/node_host/outside.js -- what reaches Node from outside: each way in beside a control in which
#       the same thing does get in. app NAME=VALUE... QUESTION [ARGUMENT...] asks the host, node an ordinary node, and
#       both set $got
app() { ask "$D/node_host" "$@"; }
node() { ask "$N/bin/node" "$@"; }
ask() {
  program="$1"; shift
  set -- "$@"
  : > "$D/env"
  while :; do case "$1" in [A-Z]*=*) printf '%s\n' "$1" >> "$D/env"; shift ;; *) break ;; esac; done
  question="$1"; shift
  (
    # spec: tests/electron/node-host.sh -- 30 s, since an inspector may wait for a debugger that never comes. ARGV0 is what
    #       the program is told its name is
    run() { exec perl -e 'alarm 30; my $p = shift; exec {$p} (delete $ENV{ARGV0} || $p), @ARGV' "$@"; }
    while IFS= read -r setting; do export "$setting"; done < "$D/env"
    export EH_KEY="$D/key.pem" EH_CERT="$D/cert.pem"
    case "$program" in
      */bin/node) export DYLD_LIBRARY_PATH="$N/lib"; run "$program" "$@" "$PWD/$U/node_host/outside.js" "$question" ;;
      *) export EH_CASE="$PWD/$U/node_host/outside.js"; export EH_QUESTION="$question"; run "$program" "$@" ;;
    esac
  ) < /dev/null > "$D/out" 2> "$D/err" || echo "exit $?" >> "$D/out"
  got="$(grep -vE '^(loaded|exiting) 0$' "$D/out" | tr '\n' ';')"
}
is() {   # NAME WANT: $got is WANT
  [ "$got" = "$2" ] || { bad "$1: '$got', not '$2'"; sed 's/^/    ! /' "$D/err" | head -8; ok=no; }
}
way() { ok=yes; name="$1"; count=$((count + 1)); }
passed() { [ "$ok" = no ] || echo "ok: $name"; }

echo "console.log('PLANTED');" > "$D/planted.js"
if [ $# = 0 ]; then
  way options_require_dropped
  both="NODE_OPTIONS=--require $D/planted.js --max-http-header-size=1234"
  app EH_FUSES=options "$both" options; is "$name" "1234, child --max-http-header-size=1234;"
  grep -qF "$D/planted.js" "$D/err" || bad "$name: nothing on stderr about what was dropped"
  node "$both" options; is "$name, control" "PLANTED;1234, child ${both#*=};"
  passed

  way options_fuse_off
  size=NODE_OPTIONS=--max-http-header-size=1234
  app "$size" options; is "$name" "16384, child unset;"
  app EH_FUSES=options "$size" options; is "$name, control" "1234, child --max-http-header-size=1234;"
  app EH_UNFILTERED=1 "$size" options   # Node itself is told to ignore the variable too
  is "$name, unfiltered" "16384, child --max-http-header-size=1234;"
  passed

  way repl_module_fuse_off
  app NODE_REPL_EXTERNAL_MODULE=/nowhere starts; is "$name" "started;"
  app EH_UNFILTERED=1 NODE_REPL_EXTERNAL_MODULE=/nowhere starts
  case "$got" in "refused: "*NODE_REPL_EXTERNAL_MODULE*"exit 98;") ;; *) is "$name, control" "a refusal" ;; esac
  passed

  way global_paths
  mkdir -p "$D/path/by-node-path" "$D/home/.node_modules/by-home"
  echo "module.exports = 'found by NODE_PATH';" > "$D/path/by-node-path/index.js"
  echo "module.exports = 'found by HOME';" > "$D/home/.node_modules/by-home/index.js"
  app EH_FUSES=options,inspect NODE_PATH="$D/path" HOME="$D/home" paths; is "$name" "MODULE_NOT_FOUND;MODULE_NOT_FOUND;"
  node NODE_PATH="$D/path" HOME="$D/home" paths; is "$name, control" "found by NODE_PATH;found by HOME;"
  passed

  way sigusr1_fuse_off
  app usr1; is "$name" "no inspector;not watched;"
  app EH_FUSES=inspect usr1; is "$name, control" "ws://127.0.0.1:PORT;watched;"
  passed

  way argument_inspect_fuse_off
  app inspect --inspect=0; is "$name" "no inspector;"
  app EH_FUSES=inspect inspect --inspect=0; is "$name, control" "ws://127.0.0.1:PORT;"
  passed

  # platform: a file named by --env-file can hold NODE_OPTIONS, which Node takes past any check of its arguments
  way argument_env_file
  echo NODE_OPTIONS=--inspect=0 > "$D/open.env"
  echo NODE_OPTIONS=--inspect-brk=0 > "$D/wait.env"
  echo NODE_OPTIONS=--inspect-wait=0 > "$D/wait2.env"
  for file in open wait wait2; do   # the options fuse on: off, it closes this way too
    app EH_FUSES=options inspect "--env-file=$D/$file.env"; is "$name, $file" "no inspector;"
    app EH_FUSES=options inspect --env-file "$D/$file.env"; is "$name, $file, apart" "no inspector;"
    app EH_FUSES=options,inspect inspect "--env-file-if-exists=$D/$file.env"; is "$name, $file, if it exists" "no inspector;"
  done
  node inspect "--env-file=$D/open.env"; is "$name, control" "ws://127.0.0.1:PORT;"
  passed

  # platform: Node looks for a file of settings in argv[0] too, which whoever starts the app chooses
  way argument_zero
  echo '{"nodeOptions": {"inspect": "0"}}' > "$D/config.json"
  for first in "--env-file=$D/open.env" "--env-file=$D/wait.env" --inspect=0 "--require=$D/planted.js" "--experimental-config-file=$D/config.json"; do
    app EH_FUSES=options ARGV0="$first" inspect; is "$name, $first" "no inspector;"
  done
  app EH_FUSES=options ARGV0=--env-file inspect "$D/open.env"; is "$name, apart" "no inspector;"
  node ARGV0="--env-file=$D/open.env" inspect; is "$name, control" "ws://127.0.0.1:PORT;"
  passed

  way unfiltered_is_refused
  app EH_UNFILTERED=known starts; is "$name" "refused: the environment was not filtered for an app;exit 98;"
  app starts; is "$name, control" "started;"
  passed

  way set_aside_and_kept
  app EH_FUSES=options,inspect OPENSSL_CONF=/c OPENSSL_MODULES=/m OPENSSL_ENGINES=/e SSL_CERT_FILE=/f aside
  is "$name" "undefined unset /c;undefined unset /m;undefined unset /e;undefined unset /f;undefined unset undefined;"
  node OPENSSL_MODULES=/m OPENSSL_ENGINES=/e SSL_CERT_FILE=/f SSL_CERT_DIR=/d aside
  is "$name, control" "undefined unset no host;/m /m no host;/e /e no host;/f /f no host;/d /d no host;"
  "$CL/llvm-nm" -u "$D/host.o" > "$D/undefined"   # the host never touches the environment, beside WebKit's threads
  if grep -E '(^| )_(getenv|setenv|unsetenv|putenv|_NSGetEnviron)$' "$D/undefined"; then bad "$name: EHNodeHost.cc uses the environment"; ok=no; fi
  grep -qE '(^| )_pthread_create$' "$D/undefined" || { bad "$name, control: no list of what EHNodeHost.cc calls"; ok=no; }
  passed

  way argument_require
  app EH_FUSES=options,inspect arguments -r "$D/planted.js" "--require=$D/planted.js" -e "console.log('PLANTED')" --trace-warnings
  is "$name" "warnings traced;"
  app arguments; is "$name, control" "not traced;"
  passed

  way sigusr1_not_blocked_in_child
  app usr1Child; is "$name" "ended;SIGUSR1;"
  got="$(perl -MPOSIX -e 'sigprocmask(SIG_BLOCK, POSIX::SigSet->new(SIGUSR1)); exec "/bin/sh", "-c", "kill -USR1 \$\$; echo survived"')"
  is "$name, control: a child that inherits it" survived
  passed

  ssl=/usr/local/mavergreen/openssl35/bin/openssl
  (
    cd "$D"
    printf '%s\n' '[req]' 'distinguished_name=n' '[n]' '[ca]' 'basicConstraints=critical,CA:TRUE' > req.cnf
    echo 'subjectAltName=DNS:localhost' > ext.cnf
    "$ssl" req -config req.cnf -extensions ca -x509 -newkey rsa:2048 -nodes -subj "/CN=node-host test CA" -days 2 -keyout ca-key.pem -out ca.pem
    "$ssl" req -config req.cnf -newkey rsa:2048 -nodes -subj /CN=localhost -keyout key.pem -out cert.csr
    "$ssl" x509 -req -in cert.csr -CA ca.pem -CAkey ca-key.pem -CAcreateserial -days 2 -extfile ext.cnf -out cert.pem
    mkdir certs
    cp ca.pem "certs/$("$ssl" x509 -hash -noout -in ca.pem).0"
  ) > "$D/ssl" 2>&1 || { bad "no test certificates"; cat "$D/ssl"; }

  way extra_ca_fuse_off
  app NODE_EXTRA_CA_CERTS="$D/ca.pem" trust; is "$name" "not trusted;"
  app EH_FUSES=options NODE_EXTRA_CA_CERTS="$D/ca.pem" trust; is "$name, control" "trusted;"
  passed

  way openssl_conf
  printf '%s\n' 'nodejs_conf = conf' '[conf]' 'ssl_conf = ssl' '[ssl]' 'system_default = all' '[all]' 'Groups = P-384' > "$D/groups.cnf"
  app EH_FUSES=options,inspect group; usual="$got"
  case "$usual" in "secp384r1;"|"other;"|*" "*|";"|"") bad "$name: without the variable the group is '$usual'"; ok=no ;; esac
  app EH_FUSES=options,inspect OPENSSL_CONF="$D/groups.cnf" group; is "$name" "$usual"
  node OPENSSL_CONF="$D/groups.cnf" group; is "$name, control" "secp384r1;"
  passed

  for variable in SSL_CERT_FILE="$D/ca.pem" SSL_CERT_DIR="$D/certs"; do
    way "$(echo "${variable%%=*}" | tr A-Z a-z)"
    for question in trust trustInWorker trustAfterChild; do
      app EH_FUSES=options,inspect "$variable" "$question"; is "$name, $question" "not trusted;"
    done
    node "$variable" trust
    case "$got" in
      "trusted;") passed ;;
      *) skip "$name: INCOMPLETE. The server is not trusted, but an ordinary node does not trust it here either ($got)" ;;
    esac
  done

  starts() {   # starts BLOB-FILE WANT: a host given that snapshot starts, and says WANT
    rc=0
    env EH_SNAPSHOT="$1" EH_CASE="$PWD/$U/node_host/snapshot_marker.js" "$D/node_host" < /dev/null > "$D/out" 2> "$D/err" || rc=$?
    got="$(grep -vE '^(loaded|exiting) 0$' "$D/out" | tr '\n' ';')"; is "$name, $(basename "$1")" "$2"
    [ "$rc" = 0 ] || { bad "$name, $(basename "$1"): exit $rc"; ok=no; }
  }
  # spec: electron/runtime/node/EHNodeHost.cc -- a guest probe has to be seen to fail, so its build can keep the pump out of
  #       every mode but the default one. The marker says which build an object is; nothing at run time chooses
  marker=EHNodeProbeDefaultModeOnly
  linked() {   # linked NAME OBJECT...: node_host with another EHNodeHost.o
    name_out="$1"; shift
    # shellcheck disable=SC2086
    "$CXX" $apple $lld -nostdlib++ "$D/main.o" "$D/filter.o" "$D/arguments.o" "$@" "$N/lib/libnode.137.dylib" "$cxx/lib/libc++.1.dylib" \
      -framework Foundation -Wl,-rpath,"$N/lib" -Wl,-rpath,/usr/local/mavergreen/libcxx22/lib -o "$D/$name_out"
  }
  compiled() {   # compiled OBJECT SOURCE FLAG...
    object="$1"; source="$2"; shift 2
    # shellcheck disable=SC2086
    "$CXX" $apple $flags -nostdinc++ -isystem "$CXX_HEADERS" -isystem "$N/include/node" -I"$R" "$@" -c "$source" -o "$D/$object"
  }
  special() {   # special PROGRAM CASE: runs the case in it, and sets $got
    rc=0
    env EH_UNGUARDED=1 EH_CASE="$PWD/$U/node_host/$2.js" "$D/$1" < /dev/null > "$D/out" 2> "$D/err" || rc=$?
    got="$(grep -vE '^(loaded|exiting) 0$' "$D/out" | tr '\n' ';')"
    [ "$rc" = 0 ] || got="$got exit $rc"
  }
  way probe_pumps_in_default_mode_only
  compiled probe.o "$R/EHNodeHost.cc" -DEH_NODE_PROBE_DEFAULT_MODE_ONLY && linked node_host_probe "$D/probe.o" || bad "$name: no build"
  special node_host_probe pump_in_common_modes
  is "$name" "in the mode: control many, timers none, files none;after it: timers many;"
  passed

  way shipped_object_has_no_probe_mode
  "$CL/llvm-nm" "$D/host.o" "$D/arguments.o" > "$D/shipped"; "$CL/llvm-nm" "$D/probe.o" > "$D/probed"
  if grep -q "$marker" "$D/shipped"; then bad "$name: $marker is in it"; ok=no; fi
  if ! grep -q " S _$marker\$" "$D/probed"; then bad "$name, control: the probe's object has no $marker"; ok=no; fi
  passed

  way core_has_no_environment_filter
  if grep -q '_EHNodeFilterEnvironment$' "$D/shipped"; then bad "$name"; ok=no; fi
  "$CL/llvm-nm" "$D/filter.o" | grep -q ' T _EHNodeFilterEnvironment$' || { bad "$name, control: EHNodeFilter.c has none either"; ok=no; }
  passed

  way nested_runs_are_counted_without_the_guard
  "$PY" -c 'import sys
text = open(sys.argv[1]).read()
guard = "if (h->depth) { h->counts.refused++; return; }"
if text.count(guard) != 2: sys.exit("EHNodeHost.cc has %d guards, not 2" % text.count(guard))
open(sys.argv[2], "w").write(text.replace(guard, "if (h->depth) h->counts.refused++;"))' "$R/EHNodeHost.cc" "$D/unguarded.cc" &&
    compiled unguarded.o "$D/unguarded.cc" -Duv_run=EHTestRunOnce &&
    "$CC" $apple -c "$U/uv_run_once.c" -o "$D/once.o" &&
    linked node_host_unguarded "$D/unguarded.o" "$D/once.o" || bad "$name: no build"
  special node_host_unguarded nested_runs_are_counted
  is "$name" "refused some, nested some;"
  passed

  way snapshot
  DYLD_LIBRARY_PATH="$N/lib" "$N/bin/node" --snapshot-blob "$D/marked.blob" --build-snapshot "$U/node_host/make-snapshot.js" > "$D/blob" 2>&1 ||
    { bad "no snapshot: $(cat "$D/blob")"; }
  starts "$D/marked.blob" "marker from the snapshot;"
  starts "$D/missing.blob" "marker undefined;"
  passed

  # platform: Node ends the process on some snapshots it can't use, so these are for the guest until they have passed there
  other=/usr/local/mavergreen/node24
  for name in snapshot_garbage snapshot_garbage_after_magic snapshot_of_another_version snapshot_of_another_release; do
    way "$name"
    if [ ! -x "$GUEST" ]; then skip "$name, outside the disposable guest: it may crash"; continue; fi
    case "$name" in
      *magic) { head -c 4 "$D/marked.blob"; head -c 100000 /dev/urandom; } > "$D/$name.blob" ;;
      *garbage) head -c 100000 /dev/urandom > "$D/$name.blob" ;;
      *version) "$PY" -c 'import sys
blob = open(sys.argv[1], "rb").read()
assert b"24.24.0" in blob
open(sys.argv[2], "wb").write(blob.replace(b"24.24.0", b"24.23.9"))' "$D/marked.blob" "$D/$name.blob" ;;
      *release)
        if [ ! -f "$other/lib/node/startup.blob" ] || grep -qF "$(cat components/node24/version)" "$other/mavergreen.plist"; then
          skip "$name: INCOMPLETE, no other release of node24 is installed"; continue
        fi
        cp "$other/lib/node/startup.blob" "$D/$name.blob" ;;
    esac
    starts "$D/$name.blob" "marker undefined;"
    passed
  done

  for name in $("$D/node_filter"); do
    count=$((count + 1))
    if "$D/node_filter" "$name" > "$D/out" 2>&1; then echo "ok: filter $name"
    else bad "filter $name (exit $?)"; sed 's/^/    /' "$D/out"; fi
  done
fi

[ "$count" != 0 ] || bad "no such case: $*"
if [ "$fail" = 0 ]; then echo "node-host OK ($count checks, $left not run)"
else echo "node-host FAILED ($count checks, $left not run)"; fi
exit "$fail"
