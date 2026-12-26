#!/bin/sh
# platform: host-agnostic -- clang22 and the pinned 10.9 SDK on any host
# spec: electron/tests/node-probes/verify.py -- the probes of guest run A, which nothing ships
#   usage: sh build/build-electron-node-probes.sh OUTDIR
#          NODE24_DIR, when set, is where build/fetch-node24.sh puts its trees, and they are kept
#          OUTDIR/probes/node/   guest-node.sh, the driver and the verifier; bin/, programs without a window; make-snapshot.js;
#                                node24-version, the release it was built with; apps/, bundles with the launcher's stand-in,
#                                each signed ad hoc under its own identifier, but for the copied one's;
#                                apps/recaulk-electron/, the runtime they share
#          OUTDIR/probes/        verify.py, its WebKit version, and guest.pf, as build/build-electron-probes.sh, which runs this,
#                                leaves them there
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ $# -eq 1 ] || { echo "usage: sh build/build-electron-node-probes.sh OUTDIR" >&2; exit 2; }
. "$ROOT/build/msc.sh"
mkdir -p "$1"
OUT="$(cd "$1" && pwd -P)"
S="$ROOT/electron/tests/node-probes"
R="$ROOT/electron/runtime"
D="$(mktemp -d "${TMPDIR:-/tmp}/electron-node-probes.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM

N="${NODE24_DIR:-$D/dist}"
sh "$ROOT/build/fetch-node24.sh" "$N" >&2
N="$(cd "$N" && pwd -P)"
env="$(sh "$SHIPYARD_SCRIPTS/cc-env.sh" --sh --arch x86_64 "$ROOT/components/clang22")"
eval "$env"
CL="$(cd "$(dirname "$CC")" && pwd -P)"
flags="$(python3 -c 'import json, sys
e = json.load(open(sys.argv[1]))
print(" ".join(["-D" + d for d in e["defines"]] + e["cxxflags"]))' "$N/node24/share/node/embedding.json")"
[ -n "$flags" ] || { echo "build-electron-node-probes: embedding.json gives no flags" >&2; exit 1; }

# platform: --no-default-config, or clang22's clang.cfg adds Recaulk's archives and a libc++ of its own to the link
apple="--no-default-config --target=x86_64-apple-macos10.9 -mmacosx-version-min=10.9 -isysroot $SDKROOT -O1 -g0 -Wall -Wextra -Wno-unused-parameter -Werror -fvisibility=hidden"
lld="-fuse-ld=lld --ld-path=$CL/ld64.lld"
rpaths="-Wl,-rpath,/usr/local/mavergreen/node24/lib -Wl,-rpath,/usr/local/mavergreen/libcxx22/lib"
libnode="$N/node24/lib/libnode.137.dylib"
libcxx="$N/libcxx22/lib/libc++.1.dylib"
node="-isystem $N/node24/include/node"
# spec: electron/tests/node-probes/hosts.m -- the second host's names, so that one library holds both
planted=-DEH_NODE_PROBE_DEFAULT_MODE_ONLY
for name in EHNodeHost EHNodeHostCreate EHNodeHostRun EHNodeEvent EHNodeReply EHNodeRequest EHNodeDepth EHNodeWake \
            EHNodeHostStop EHNodeHostEnd EHNodeHostCounts; do
  planted="$planted -D$name=Planted$name"
done

P="$OUT/probes/node"
rm -rf "$P"
mkdir -p "$P/bin" "$P/apps/recaulk-electron"
# shellcheck disable=SC2086
{
  "$CXX" $apple $flags -nostdinc++ -isystem "$CL/../include/c++/v1" $node -c "$R/node/EHNodeHost.cc" -o "$D/host.o"
  "$CXX" $apple $flags $planted -nostdinc++ -isystem "$CL/../include/c++/v1" $node -c "$R/node/EHNodeHost.cc" -o "$D/planted-host.o"
  "$CXX" $apple $flags -nostdinc++ -isystem "$CL/../include/c++/v1" $node -I"$R/node" -c "$R/node/runasnode.cc" -o "$D/runasnode.o"
  "$CC" $apple -std=c99 -c "$R/node/EHNodeArguments.c" -o "$D/arguments.o"
  "$CC" $apple -std=c99 -c "$R/node/EHNodeFilter.c" -o "$D/filter.o"
  "$CC" $apple -std=c99 -c "$R/node/EHNodeSnapshot.c" -o "$D/snapshot.o"
  "$CC" $apple -std=c99 -c "$R/loader/EHNodeFacts.c" -o "$D/facts.o"
  # platform: the Keychain calls and the sheet's are 10.9's own, though its SDK calls some of them deprecated
  objc="-fblocks -fno-objc-arc -Wno-deprecated-declarations"
  "$CC" $apple $objc -c "$S/hosts.m" -o "$D/hosts.o"
  "$CC" $apple $objc $planted -c "$S/hosts.m" -o "$D/planted-hosts.o"
  "$CC" $apple $objc -c "$S/probe.m" -o "$D/probe.o"
  "$CC" $apple $objc -c "$S/cases.m" -o "$D/cases.o"

  # spec: plan § 3 -- libnode is a load command ahead of WebKit
  "$CXX" $apple $lld -nostdlib++ -dynamiclib -install_name @rpath/probe.dylib "$D/probe.o" "$D/cases.o" "$D/hosts.o" \
    "$D/planted-hosts.o" "$D/host.o" "$D/planted-host.o" "$D/arguments.o" "$D/snapshot.o" "$libnode" "$libcxx" \
    -framework Cocoa -framework WebKit -framework Security -framework Carbon $rpaths -o "$P/apps/recaulk-electron/probe.dylib"
  "$CXX" $apple $lld -nostdlib++ -dynamiclib -install_name @rpath/runasnode.137.dylib "$D/runasnode.o" "$D/filter.o" "$D/snapshot.o" \
    "$D/facts.o" "$libnode" "$libcxx" -framework CoreFoundation $rpaths -o "$P/apps/recaulk-electron/runasnode.137.dylib"
  "$CC" $apple $lld -std=c99 -dynamiclib -install_name @rpath/runtime.dylib "$S/loader.c" "$D/filter.o" "$D/facts.o" \
    -framework CoreFoundation -o "$P/apps/recaulk-electron/runtime.dylib"

  # platform: an addon finds napi_* by flat lookup in the libnode that is there already, as Paseo's does (plan § 3)
  addon="-std=c99 $node -bundle -undefined dynamic_lookup"
  "$CC" $apple $lld $addon "$S/addon.c" -o "$P/apps/recaulk-electron/addon.node"
  "$CC" $apple -Wno-deprecated-declarations $lld $addon "$S/keychain-addon.c" -framework Security -framework CoreFoundation \
    -o "$P/apps/recaulk-electron/keychain-addon.node"

  "$CC" $apple $lld -std=c99 "$S/tick.c" -framework CoreFoundation -o "$P/bin/tick"
  "$CC" $apple $lld -std=c99 "$S/logout.c" -framework ApplicationServices -framework Carbon -o "$P/bin/logout"
  for tool in fds crasher ask; do "$CC" $apple $lld -std=c99 "$S/$tool.c" -o "$P/bin/$tool"; done
}
# spec: build/build-electron-launcher.sh (branch electron-launcher) -- the launcher's flags. WebKit reads the SDK version that
#       the linker writes into this executable, and the signature goes into the header's padding
env -i PATH=/usr/bin:/bin "$CC" --no-default-config --target=x86_64-apple-macos10.9 -mmacosx-version-min=10.9 \
  -isysroot "$SDKROOT" -std=c99 -Os -g0 -Wall -Wextra -Werror -pedantic \
  -fuse-ld=lld "--ld-path=$CL/ld64.lld" -Wl,-headerpad,0x400 -Wl,-dead_strip -Wl,-x \
  "$ROOT/electron/tests/runasnode/launcher.c" -o "$D/launcher"

# apps begin
bundle() {   # bundle NAME IDENTIFIER PROGRAM [VERSION [OLD-NAME]]: an update has the OLD-NAME inside
  contents="$P/apps/$1.app/Contents"
  mkdir -p "$contents/MacOS" "$contents/Resources"
  cp "$3" "$contents/MacOS/${5:-$1}"
  chmod 755 "$contents/MacOS/${5:-$1}"      # one that `cat` wrote is no program yet: run 51919168244 could not start H
  cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundleName</key><string>${5:-$1}</string>
<key>CFBundleExecutable</key><string>${5:-$1}</string>
<key>CFBundleVersion</key><string>${4:-1.0}</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>10.9</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
}
# spec: electron/tests/node-probes/run_node_probes.py n8 -- E is signed as these are, without its Info.plist
for app in "Node Probe:probe" "Node Cover:cover" "Node Keys E:keys-e"; do
  name="${app%%:*}"; id="dev.mavergreen.recaulk.node-${app#*:}"
  cp "$D/launcher" "$D/signed"
  python3 -B "$S/sign.py" "$id" "$D/signed"
  bundle "$name" "$id" "$D/signed"
done
# spec: electron/tests/node-probes/run_node_probes.py n8 -- in run 51905742901 an app could read its own Keychain item only when
#       its signature bound its Info.plist
for app in "Node Keys A:keys-a" "Node Keys B:keys-b"; do
  name="${app%%:*}"; id="dev.mavergreen.recaulk.node-${app#*:}"
  bundle "$name" "$id" "$D/launcher"
  python3 -B "$S/sign.py" "$id" "$P/apps/$name.app/Contents/MacOS/$name" "$P/apps/$name.app/Contents/Info.plist"
done
# spec: electron/tests/node-probes/run_node_probes.py n8 -- updates, which differ from the app in its version alone, and H,
#       another program that claims to be G
keys="dev.mavergreen.recaulk.node-keys"
{ cat "$D/launcher"; printf 'another program'; } > "$D/another"
bundle "Node Keys F" "$keys-a" "$D/launcher" 1.1 "Node Keys A"
bundle "Node Keys G" "$keys-g" "$D/launcher"
bundle "Node Keys G updated" "$keys-g" "$D/launcher" 1.1 "Node Keys G"
bundle "Node Keys H" "$keys-g" "$D/another"
python3 -B "$S/sign.py" "$keys-a" "$P/apps/Node Keys F.app/Contents/MacOS/Node Keys A" "$P/apps/Node Keys F.app/Contents/Info.plist"
for app in "Node Keys G:Node Keys G" "Node Keys G updated:Node Keys G" "Node Keys H:Node Keys H"; do
  contents="$P/apps/${app%%:*}.app/Contents"
  python3 -B "$S/sign.py" --named "$keys-g" "$contents/MacOS/${app#*:}" "$contents/Info.plist"
done
# A's launcher, its signature included, in another app's bundle
bundle "Node Keys C" dev.mavergreen.recaulk.node-keys-c "$P/apps/Node Keys A.app/Contents/MacOS/Node Keys A"
# apps end

cp "$S/probe.js" "$P/apps/recaulk-electron/"
cp "$ROOT/electron/tests/unit/node_host/make-snapshot.js" "$S/guest-node.sh" "$S/run_node_probes.py" "$S/verify.py" \
  "$R/node/record-snapshot.sh" "$P/"
cp "$ROOT/components/node24/version" "$P/node24-version"
cp "$ROOT/electron/tests/probes/verify.py" "$ROOT/electron/tests/probes/guest.pf" "$OUT/probes/"
cp "$ROOT/components/aquawebkit/version" "$OUT/probes/aquawebkit-version"
