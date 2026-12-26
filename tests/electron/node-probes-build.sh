#!/bin/sh
# platform: host-agnostic -- builds the probes of Node in the app with clang22 on any host; runs those without a window on 10.9
# spec: build/build-electron-node-probes.sh -- every program is for 10.9, libnode comes before WebKit, what runs plain Node links
#       nothing that draws, the launchers are signed as N8 needs them, and the driver asks for no case that the app lacks
#   usage: sh tests/electron/node-probes-build.sh [DIR]
#          DIR is a build's probes/ directory to check, as build/build-electron-probes.sh leaves it; without one, this builds
#          NODE24_DIR, when set, is where build/fetch-node24.sh puts its trees, and they are kept
#          On 10.9, where there is a node24 tree and what it needs is installed, it also runs harmless cases: no window, no input,
#          no Keychain, no crash. The rest runs in the disposable guest only
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/../.."
. build/msc.sh
S=electron/tests/node-probes
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/node-probes-build.XXXXXX")"
D="$(cd "$D" && pwd -P)"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3"; exit 1; }

if [ $# -eq 0 ]; then
  NODE24_DIR="${NODE24_DIR:-$D/dist}"
  export NODE24_DIR
  sh build/build-electron-node-probes.sh "$D/out"
  set -- "$D/out/probes"
fi
P="$(cd "$1/node" && pwd -P)"
CL="$(sh build/fetch-clang22.sh)"
otool="$CL/bin/llvm-otool"
runtime="$P/apps/recaulk-electron"

same() { cmp -s "$1" "$2" || bad "$2 is not the checkout's $1"; }
for f in guest-node.sh run_node_probes.py verify.py; do same "$S/$f" "$P/$f"; done
same "$S/probe.js" "$runtime/probe.js"
same electron/tests/unit/node_host/make-snapshot.js "$P/make-snapshot.js"
same components/node24/version "$P/node24-version"
same electron/runtime/node/record-snapshot.sh "$P/record-snapshot.sh"
same electron/tests/probes/guest.pf "$P/../guest.pf"
same electron/tests/probes/verify.py "$P/../verify.py"
same components/aquawebkit/version "$P/../aquawebkit-version"

# loads FILE: the dylibs it links, in order
loads() {
  "$otool" -l "$1" | awk '$1 == "cmd" { on = ($2 ~ /_DYLIB$/ && $2 != "LC_ID_DYLIB") } on && $1 == "name" { print $2 }'
}
apps="Node Probe:probe
Node Cover:cover
Node Keys A:keys-a
Node Keys B:keys-b
Node Keys C:keys-a
Node Keys E:keys-e"
programs="$P/bin/tick $P/bin/logout $P/bin/fds $P/bin/crasher $P/bin/ask"
libraries="$runtime/runtime.dylib $runtime/probe.dylib $runtime/runasnode.137.dylib $runtime/addon.node $runtime/keychain-addon.node"
for_mavericks() {
  [ -f "$1" ] || { bad "there is no $1"; return 0; }
  archs="$("$CL/bin/llvm-lipo" -info "$1" | sed -n 's/.*: //p' | xargs)"
  [ "$archs" = x86_64 ] || bad "$1 is $archs, not x86_64 only"
  versions="$("$otool" -l "$1" | awk '$1 == "cmd" { on = ($2 == "LC_VERSION_MIN_MACOSX") } on && ($1 == "version" || $1 == "sdk") { print $2 }' | xargs)"
  [ "$versions" = "10.9 10.9" ] || bad "$1 has the floor and SDK '$versions', not 10.9 for both"
  foreign="$(loads "$1" | grep -v -e '^/usr/lib/' -e '^/System/Library/Frameworks/' -e '^@rpath/libnode\.137\.dylib$' -e 'libc++\.1\.dylib$' || :)"
  [ -z "$foreign" ] || bad "$1 loads $foreign"
}
IFS_WAS=$IFS
for file in $programs $libraries; do for_mavericks "$file"; done

number() { loads "$runtime/probe.dylib" | grep -n "$1" | sed -n '1s/:.*//p'; }
libnode="$(number '/libnode\.137\.dylib$')"; webkit="$(number '/WebKit\.framework/')"
[ "${libnode:-99}" -lt "${webkit:-0}" ] || bad "probe.dylib loads libnode at ${libnode:-no place} and WebKit at ${webkit:-none}: it must come first"
drawing="$(loads "$runtime/runasnode.137.dylib" | grep -e AppKit -e Cocoa -e WebKit -e Carbon -e ApplicationServices || :)"
[ -z "$drawing" ] || bad "runasnode.137.dylib links $drawing"

IFS='
'
for app in $apps; do
  IFS=$IFS_WAS
  name="${app%%:*}"
  launcher="$P/apps/$name.app/Contents/MacOS/$name"
  for_mavericks "$launcher"
  [ "$(loads "$launcher")" = /usr/lib/libSystem.B.dylib ] || bad "$name links more than libSystem"
  # codesign's own reading of it, where there is one
  if [ "$(sw_vers -productVersion 2>/dev/null | cut -d. -f1-2)" = 10.9 ]; then
    # platform: beside an Info.plist that it doesn't bind, codesign refuses the file, but not the running process (sign.py)
    cp "$launcher" "$D/loose"
    case "$name" in "Node Keys "[ABC]) ;; *) codesign -v "$D/loose" 2> "$D/codesign" || bad "$name's signature: $(cat "$D/codesign")" ;; esac
    codesign -d -vvv "$D/loose" 2>&1 | grep -q "^Identifier=dev\.mavergreen\.recaulk\.node-${app#*:}$" || bad "$name has another identifier"
  fi
  IFS='
'
done
IFS=$IFS_WAS
cmp -s "$P/apps/Node Keys A.app/Contents/MacOS/Node Keys A" "$P/apps/Node Keys C.app/Contents/MacOS/Node Keys C" ||
  bad "Keys C's launcher is not a copy of Keys A's"
! cmp -s "$P/apps/Node Keys A.app/Contents/MacOS/Node Keys A" "$P/apps/Node Keys B.app/Contents/MacOS/Node Keys B" ||
  bad "Keys A and Keys B are one program"

# spec: electron/tests/node-probes/sign.py -- every page's hash and the identifier, read back on any host
python3 -B - "$S" "$P/apps" <<'PY' || bad "a launcher's signature is not what sign.py makes"
import glob
import hashlib
import os
import struct
import sys

seen = {}
for path in sorted(glob.glob(os.path.join(sys.argv[2], "*.app", "Contents", "MacOS", "*"))):
    with open(path, "rb") as f:
        data = f.read()
    at, sign = 32, None
    for _ in range(struct.unpack_from("<I", data, 16)[0]):
        command, length = struct.unpack_from("<II", data, at)
        if command == 0x1d:
            sign = struct.unpack_from("<II", data, at + 8)
        at += length
    assert sign, path + " is not signed"
    assert sign[0] + sign[1] == len(data), path + " goes on after its signature"
    directory = sign[0] + struct.unpack_from(">I", data, sign[0] + 16)[0]
    fields = struct.unpack_from(">IIIIIIIII", data, directory)
    assert fields[0] == 0xfade0c02 and fields[3] == 2 and fields[8] == sign[0], path + " has another code directory"
    name = data[directory + fields[5]:].split(b"\0", 1)[0].decode()
    for n in range(fields[7]):
        page = data[n * 4096:min((n + 1) * 4096, sign[0])]
        slot = directory + fields[4] + 20 * n
        assert data[slot:slot + 20] == hashlib.sha1(page).digest(), "%s: page %d changed after it was signed" % (path, n)
    assert (fields[7] - 1) * 4096 < sign[0] <= fields[7] * 4096, path + " has pages that nothing vouches for"
    title = os.path.basename(path)
    seen[title] = name
    # slot -1 is Info.plist's. C has A's launcher, so its signature binds A's
    of = "Node Keys A" if title == "Node Keys C" else title
    with open(os.path.join(sys.argv[2], of + ".app", "Contents", "Info.plist"), "rb") as f:
        wanted = hashlib.sha1(f.read()).digest() if of in ("Node Keys A", "Node Keys B") else bytes(20)
    slot = directory + fields[4] - 20
    assert data[slot:slot + 20] == wanted, path + " binds another Info.plist, or none"
assert len(seen) == 6 and len(set(seen.values())) == 5 and seen["Node Keys A"] == seen["Node Keys C"], seen
PY

# spec: electron/tests/node-probes/run_node_probes.py App -- a case the app does not have would be a lost guest run
sed -n '/cases begin/,/cases end/s/.*{"\([a-z0-9_]*\)".*/\1/p' "$S/cases.m" | sort -u > "$D/has"
sed -n -e 's/.*App(self, "\([a-z0-9_]*\)".*/\1/p' -e 's/.*arguments("\([a-z]*\)").*/\1/p' "$S/run_node_probes.py" | sort -u > "$D/asks"
[ -s "$D/has" ] && [ -s "$D/asks" ] || bad "read no case from cases.m or run_node_probes.py"
missing="$(comm -13 "$D/has" "$D/asks" | xargs)"
[ -z "$missing" ] || bad "the driver asks for cases the app lacks: $missing"
unused="$(comm -23 "$D/has" "$D/asks" | xargs)"
[ -z "$unused" ] || bad "nothing asks for the app's cases: $unused"

if [ "$(uname -s)" != Darwin ] || [ "$(sw_vers -productVersion | cut -d. -f1-2)" != 10.9 ]; then
  echo "node-probes-build: not 10.9, so nothing was run"
elif [ ! -d "${NODE24_DIR:-/nonexistent}/node24" ] || [ ! -d /usr/local/mavergreen/openssl35 ] || [ ! -d /usr/local/mavergreen/libcxx22 ]; then
  echo "node-probes-build: no NODE24_DIR, or no openssl35 or libcxx22 installed, so nothing was run"
else
  N="$(cd "$NODE24_DIR" && pwd -P)/node24"
  # spec: electron/tests/node-probes/probe.m -- the app itself refuses any case that is not harmless outside the guest
  printf '#!/bin/sh\n' > "$D/marker"
  chmod +x "$D/marker"
  env RECAULK_ELECTRON_PROBES=true GUEST_MARKER="$D/marker" NODE_PROBES_WINDOWLESS=1 NODE_PROBES_SUDO=no \
    DYLD_LIBRARY_PATH="$N/lib" NODE_PROBE_PREFIX="$N" PYTHONDONTWRITEBYTECODE=1 /usr/bin/python "$P/run_node_probes.py" session "$D/state" \
    n1:planted:panel n1:real:panel n6:main:off n6:main:on > "$D/log" 2>&1 || bad "run_node_probes.py exited $?"
  status=0
  /usr/bin/python -B "$P/verify.py" "$D/log" > "$D/verdict" || status=$?
  python3 -B - "$S" "$D/log" "$D/verdict" "$status" <<'PY' || { bad "the windowless probes"; cat "$D/log"; cat "$D/verdict"; }
import sys
sys.path.insert(0, sys.argv[1])
import verify
with open(sys.argv[2], encoding="utf-8") as log:
    reports, wrong = verify.read_log(log)
assert not wrong, wrong
assert len(reports) == 4, sorted(reports)
for case, pump, want in (("planted:panel", "default", "FAIL"), ("real:panel", "common", "PASS")):
    said = verify.n1_case(reports["n1", case][-1], "panel", pump)
    assert said[0] == want, (case, said)
for case, leaks in (("main:off", True), ("main:on", False)):
    children = reports["n6", case][0]["children"]
    leaked = [one for name in verify.N6_LEAK_WITHOUT for one in set(children[name]["open"]) - set(children[name]["asked"]) if one > 2]
    assert bool(leaked) == leaks, (case, children)
with open(sys.argv[3]) as verdict:      # with most of the run missing
    assert verdict.read().splitlines()[-1] == "node: INCOMPLETE" and sys.argv[4] == "1"
PY
fi

[ "$fail" = 0 ] || exit 1
echo 'electron node-probes-build OK'
