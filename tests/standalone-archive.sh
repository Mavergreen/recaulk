#!/bin/sh
# platform: host-agnostic -- check-standalone-archive.sh --run starts the archive's bin/ programs from a spaced path
#           only on a Mac that runs x86_64, and says elsewhere that it did not; every other check reads files
# spec: README.md "How to use" and the conventions SKILL.md "Standalone archive" -- package-pkg.sh writes
#       recaulk-<version>-macos-x86_64.tar.gz first, the tree unpacked anywhere, which check-standalone-archive.sh passes
#       with no findings, and stages the pkg from it: the pkg's tree is the archive's, plus the manifest and the pkg's
#       own helpers, and the kexts, their LaunchDaemon and the updater are outside it, never in the archive
set -eu
cd "$(dirname "$0")/.."
. build/lib.sh
B="$(recaulk_build_dir)"
[ -f "$B/stage/usr/local/mavergreen/recaulk/lib/librecaulk.a" ] || { echo "not built: run sh build/build-lib.sh first"; exit 77; }
fail() { echo "FAIL: $*"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/standalone-archive.XXXXXX")"   # template: 10.9 BSD mktemp requires one
trap 'rm -rf "${tmp:?}"' EXIT
mkdir -p "$tmp/build"
cp -R "$B/stage" "$tmp/build/stage"
cp "$B/build-tools.txt" "$tmp/build/"
V=20261005.1
app="$(RECAULK_BUILD="$tmp/build" sh build/build-updater.sh "$V" 2>"$tmp/updater.log")" \
  || { cat "$tmp/updater.log"; fail "the updater did not build"; }
pkg="$(BUILD="$tmp/build" UPD_APP="$app" VERSION="$V" sh build/package-pkg.sh 2>"$tmp/pkg.log")" \
  || { cat "$tmp/pkg.log"; fail "package-pkg.sh failed"; }
A="$(dirname "$pkg")/recaulk-$V-macos-x86_64.tar.gz"
[ -f "$A" ] || fail "package-pkg.sh wrote no $(basename "$A") beside $(basename "$pkg")"

sh "$SHIPYARD_SCRIPTS/pkg_read.sh" payload "$pkg" dev.mavergreen.recaulk "$tmp/pkg" >/dev/null \
  || fail "the pkg's payload does not unpack"
P="$tmp/pkg/usr/local/mavergreen/recaulk"
[ -f "$P/mavergreen.plist" ] || fail "the pkg has no manifest"
rc=0; sh "$SHIPYARD_SCRIPTS/check-standalone-archive.sh" --run --plist "$P/mavergreen.plist" --repo . "$A" \
  > "$tmp/check" 2>&1 || rc=$?
cat "$tmp/check"
[ "$rc" = 0 ] || fail "check-standalone-archive.sh has findings on $(basename "$A") (exit $rc)"

T="recaulk-$V"
tar -tzf "$A" | sed 's|/$||' | LC_ALL=C sort > "$tmp/list"
for f in lib/libRecaulkSystem.dylib lib/libRecaulkObjC.dylib lib/librecaulk.a lib/stand-in/libRecaulkAppKit.dylib \
         bin/recaulk-config \
         bin/recaulk-materialize share/recaulk/version share/sdk-metadata/recipes.json; do
  grep -qxF "$T/$f" "$tmp/list" || fail "the archive lacks $T/$f"
done
# spec: README.md "The kernel back-fill kext" -- the kexts, their LaunchDaemon and the pkg's install helpers are the
#       pkg's alone: they name the install location, or need root
bad="$(grep -E "^$T/(Library|libexec/mavergreen)(/|\$)|^$T/mavergreen\.plist\$|\.kext(/|\$)" "$tmp/list" || :)"
[ -z "$bad" ] || fail "the archive carries what only the pkg installs: $bad"

mkdir "$tmp/x"
tar -xpzf "$A" -C "$tmp/x"
X="$tmp/x/$T"
recaulk_tools
id="$("$OTOOL" -D "$X/lib/libRecaulkSystem.dylib" | sed 1d)"
[ "$id" = @rpath/libRecaulkSystem.dylib ] || fail "the archive's libRecaulkSystem.dylib is named '$id', not @rpath/libRecaulkSystem.dylib"
[ "$(cat "$X/share/recaulk/version")" = "$V" ] || fail "the archive's share/recaulk/version is '$(cat "$X/share/recaulk/version")', not $V"
[ "$(sh "$X/bin/recaulk-config" --version)" = "$V" ] || fail "the archive's recaulk-config --version is not $V"

# spec: the conventions SKILL.md "Standalone archive" -- the pkg's tree is derived from the archive's and nothing else:
#       the same entries, modes and bytes, plus the manifest and stage_product.sh's helpers
inv() { (cd "$1" && find . | LC_ALL=C sort | while IFS= read -r e; do
  if [ -L "$e" ]; then printf '%s l %s\n' "$e" "$(readlink "$e")"
  elif [ -d "$e" ]; then printf '%s d %s\n' "$e" "$(ls -ld "$e" | cut -c1-10)"
  else printf '%s f %s %s\n' "$e" "$(ls -ld "$e" | cut -c1-10)" "$(cksum < "$e")"; fi
done); }
inv "$X" > "$tmp/archive.inv"
inv "$P" | grep -Ev '^\./(mavergreen\.plist|libexec|libexec/mavergreen|libexec/mavergreen/(pre-uninstall|kext-sig-exception)) ' \
  > "$tmp/pkg.inv"
diff "$tmp/archive.inv" "$tmp/pkg.inv" > "$tmp/inv.diff" \
  || { cat "$tmp/inv.diff"; fail "the pkg's tree is not the archive's plus the manifest and libexec/mavergreen"; }
for f in pre-uninstall kext-sig-exception; do
  [ -x "$P/libexec/mavergreen/$f" ] || fail "the pkg has no libexec/mavergreen/$f"
done
outside="$(cd "$tmp/pkg" && find . \( -type f -o -type l \) -not -path './usr/local/mavergreen/recaulk/*' \
  -not -path './Library/Application Support/Mavergreen/recaulk-updater.app/*' | LC_ALL=C sort | tr '\n' ' ')"
[ "$outside" = "./Library/Extensions/RecaulkKPI.kext/Contents/Info.plist ./Library/Extensions/RecaulkKPI.kext/Contents/MacOS/RecaulkKPI ./Library/Extensions/RecaulkKernelFixes.kext/Contents/Info.plist ./Library/Extensions/RecaulkKernelFixes.kext/Contents/MacOS/RecaulkKernelFixes ./Library/LaunchAgents/dev.mavergreen.recaulk-updatecheck.plist ./Library/LaunchDaemons/dev.mavergreen.recaulk.kernelfixes.plist " ] \
  || fail "the pkg's files outside the tree and the updater are not the kexts, the LaunchDaemon and the update check: $outside"
echo "standalone-archive OK -> $(basename "$A")"
