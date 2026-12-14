#!/bin/sh
# platform: host-agnostic
#   usage: UPD_APP=<recaulk-updater.app> VERSION=<version> sh build/package-pkg.sh     prints OUT/recaulk-VERSION.pkg
#          (OUT defaults to the build tree's out/). Archive first: the build tree's stage, copied, becomes
#          OUT/recaulk-VERSION-macos-x86_64.tar.gz, the tree unpacked anywhere; the pkg is staged from that archive,
#          and the kexts, their LaunchDaemon and the pkg's own helpers are added outside it. Also writes
#          OUT/build-info-release.txt: the pins and the build tools that build-tools.txt in the build tree and
#          beside the updater record
set -eu
SELF="$(cd "$(dirname "$0")" && pwd)"
MAVERICKS_ROOT="$(cd "$SELF/.." && pwd)"; export MAVERICKS_ROOT
. "$SELF/lib.sh"

BUILD="${BUILD:-$(recaulk_build_dir)}"
OUT="${OUT:-$BUILD/out}"
: "${UPD_APP:?package-pkg: UPD_APP (built updater .app) required}"
: "${VERSION:?package-pkg: VERSION (full version) required}"
[ -x "$UPD_APP/Contents/MacOS/recaulk-updater" ] \
  || { echo "package-pkg: $UPD_APP has no executable Contents/MacOS/recaulk-updater -- not a built updater; run build/build-updater.sh" >&2; exit 1; }
for f in "$BUILD/build-tools.txt" "$(dirname "$UPD_APP")/build-tools.txt"; do
  [ -s "$f" ] || { echo "package-pkg: no $f -- the build tools that built what ships must be recorded" >&2; exit 1; }
done
SCRIPTS="$SHIPYARD_SCRIPTS"
ID="dev.mavergreen.recaulk"
ARCHIVE="$OUT/recaulk-$VERSION-macos-x86_64.tar.gz"
# spec: the conventions SKILL.md "Standalone archive" -- the archive is staged from a root holding the tree alone, a copy:
#       the build tree's stage stays what build-lib.sh made, and a stale pkg run cannot leak into the archive
SA="$OUT/standalone-root"
STAGE="$OUT/pkg-root"
TREE="$SA/usr/local/mavergreen/recaulk"
mkdir -p "$OUT"
rm -rf "${SA:?}" "${STAGE:?}"
rm -f "$OUT"/recaulk-*.pkg "$OUT"/recaulk-*-macos-*.tar.gz "$OUT"/build-info-*.txt
mkdir -p "$SA/usr/local/mavergreen"
cp -pR "$BUILD/stage/usr/local/mavergreen/recaulk" "$TREE"
recaulk_tools

# spec: README.md "Materializing an SDK view" -- built here, where the release's VERSION is known, since its stamp
#       records it; beside ../share/sdk-metadata, which it reads
mkdir -p "$TREE/bin"
RECAULK_VERSION="$VERSION" sh "$MAVERICKS_ROOT/build/build-materialize.sh" mac "$TREE/bin/recaulk-materialize" >&2
chmod 755 "$TREE/bin/recaulk-materialize"
# spec: README.md "How to use" -- recaulk-config --version reads share/recaulk/version: the release's VERSION, here
#       where it is known; the stage's says unknown (build/build-tree.sh). The pkg is staged from this archive
printf '%s\n' "$VERSION" > "$TREE/share/recaulk/version"
# spec: tests/package-pkg.sh -- consumers read share/ as themselves: drydock-objc receipt (via objc-source-inventory.sh) writes the
#       receipt owner-only, and a mode in the staged tree is what the pkg installs, so every file there is made 0644
find "$TREE/share" -type d -exec chmod 755 {} +
find "$TREE/share" -type f -exec chmod 644 {} +
sh "$SCRIPTS/assert_binary_compatible.sh" "$TREE/lib/libRecaulkSystem.dylib" >&2
# spec: README.md "libRecaulkObjC.dylib" -- the run-time Objective-C back-fills load on 10.9 too. The dylib defines
#       the methods its groups provide (src/objc/providers.json), so their names are in its __objc_methname as method
#       names, not sends; the guard's selector list is told those, and every other post-10.9 selector still fails
provided_sels=$(python3 -I - "$MAVERICKS_ROOT/src/objc/providers.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
s = {p['selector'] for p in d.get('legacy_providers', [])}
s |= {m['selector'] for p in d.get('providers', []) for m in p['methods']}
print('|'.join(sorted(s)))
PY
)
MAVERICKS_ALLOW_SELECTORS="$provided_sels" sh "$SCRIPTS/assert_binary_compatible.sh" "$TREE/lib/libRecaulkObjC.dylib" >&2
# spec: README.md "Stand-in classes" -- the shim loads on 10.9 too
sh "$SCRIPTS/assert_binary_compatible.sh" "$TREE/lib/stand-in/libRecaulkAppKit.dylib" >&2
# spec: INGREDIENTS.md "Conformance deviations", arm64 -- recaulk-materialize is universal wherever the compiler
#       targets arm64 (tests/package-pkg.sh demands that slice then); the guard checks each slice it carries. It stays
#       universal in the x86_64 archive too, the same bytes as the pkg's: the deviation covers the pkg, and
#       check-standalone-archive.sh judges each slice's own pins, not the archive's arch
MAVERICKS_ALLOW_ARCHS="$("$LIPO" -archs "$TREE/bin/recaulk-materialize")" \
  sh "$SCRIPTS/assert_binary_compatible.sh" "$TREE/bin/recaulk-materialize" >&2

# spec: the conventions SKILL.md "Standalone archive" -- archive first; stage_pkg_from_archive.sh judges it with
#       check-standalone-archive.sh and derives the pkg's root from it only when it passes.
#       packaging/recaulk.standalone-bundled is empty: Recaulk requires no product, so the archive bundles none
sh "$SCRIPTS/stage_standalone.sh" "$SA" recaulk "$VERSION" x86_64 "$ARCHIVE" >&2
sh "$SCRIPTS/stage_pkg_from_archive.sh" --repo "$MAVERICKS_ROOT" \
  "$ARCHIVE" "$MAVERICKS_ROOT/packaging/recaulk.standalone-bundled" "$STAGE"
rm -rf "${SA:?}"

# spec: README.md "The kernel back-fill kext" -- built here, where the release's VERSION is known, since its
#       CFBundleVersion is the release; staged where 10.9 loads third-party kexts, so the manifest's outside list has it.
#       The kexts, their LaunchDaemon and stage_product.sh's helpers (libexec/mavergreen) are the pkg's alone
VERSION="$VERSION" sh "$SELF/build-kext.sh" "$OUT/kext" >&2
mkdir -p "$STAGE/Library/Extensions"
cp -R "$OUT/kext/RecaulkKPI.kext" "$STAGE/Library/Extensions/"
# platform: kextd refuses a kext writable by anyone but root (kext_tools 10.9, checkFileOwnership)
find "$STAGE/Library/Extensions/RecaulkKPI.kext" -type d -exec chmod 755 {} +
find "$STAGE/Library/Extensions/RecaulkKPI.kext" -type f -exec chmod 644 {} +
chmod 755 "$STAGE/Library/Extensions/RecaulkKPI.kext/Contents/MacOS/RecaulkKPI"
# spec: README.md "The kernel-fixes kext" -- the second kext, staged as the first, and the LaunchDaemon that loads it
#       at boot (not in Safe Boot), which uninstall unloads and removes with it
KEXT_SRC="$MAVERICKS_ROOT/src/kfix" KEXT_NAME=RecaulkKernelFixes VERSION="$VERSION" sh "$SELF/build-kext.sh" "$OUT/kfix" >&2
cp -R "$OUT/kfix/RecaulkKernelFixes.kext" "$STAGE/Library/Extensions/"
find "$STAGE/Library/Extensions/RecaulkKernelFixes.kext" -type d -exec chmod 755 {} +
find "$STAGE/Library/Extensions/RecaulkKernelFixes.kext" -type f -exec chmod 644 {} +
chmod 755 "$STAGE/Library/Extensions/RecaulkKernelFixes.kext/Contents/MacOS/RecaulkKernelFixes"
mkdir -p "$STAGE/Library/LaunchDaemons"
cp "$MAVERICKS_ROOT/packaging/kernelfixes-loader.plist" "$STAGE/Library/LaunchDaemons/dev.mavergreen.recaulk.kernelfixes.plist"
chmod 644 "$STAGE/Library/LaunchDaemons/dev.mavergreen.recaulk.kernelfixes.plist"

SCR="$OUT/pkg-scripts"; rm -rf "$SCR"
# spec: tests/package-pkg.sh -- the universal recaulk-materialize is the one host program slim thins on install
sh "$SCRIPTS/stage_product.sh" --stage "$STAGE" --product recaulk \
  --name "Recaulk for Mavericks" --version "$VERSION" --updater-app "$UPD_APP" \
  --postinstall-hook "$MAVERICKS_ROOT/packaging/postinstall-hook.sh" --scripts-out "$SCR" \
  --boot-kext dev.mavergreen.recaulk.kernelfixes --slim-host bin/recaulk-materialize >&2

mkdir -p "$OUT/component"
comp="$OUT/component/recaulk-component.pkg"
sh "$SCRIPTS/build_component_pkg.sh" --root "$STAGE" --identifier "$ID" --version "$VERSION" --scripts "$SCR" \
  --install-location / --out "$comp" >&2

final="$OUT/recaulk-${VERSION}.pkg"
sh "$SCRIPTS/set_install_floor.sh" --identifier "$ID" --title "Recaulk for Mavericks ${VERSION}" \
  --component "$comp" --out "$final" --host-arch x86_64 --require-scripts >&2

pin() { tr -d ' \t\n' < "$MAVERICKS_ROOT/components/$1/version"; }
set -- variant=release arch=x86_64 prefix=/usr/local/mavergreen/recaulk pkg="recaulk-$VERSION.pkg" identifier="$ID" \
  clang22="$(pin clang22)" cctools="$(pin cctools)" drydock="$(pin drydock)" macports-legacy-support="$(macports_pin REF)"
for f in "$BUILD/build-tools.txt" "$(dirname "$UPD_APP")/build-tools.txt"; do
  while IFS= read -r l; do set -- "$@" "$l"; done < "$f"
done
sh "$SCRIPTS/build-info.sh" "$OUT/build-info-release.txt" "$@"

printf '%s\n' "$final"
