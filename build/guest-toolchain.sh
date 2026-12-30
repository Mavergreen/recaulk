#!/bin/sh
# platform: host-agnostic -- --fetch runs on the Linux runner that hands the 10.9 guest its packages
#   usage: sh build/guest-toolchain.sh
#          Prints, one "<product> <version>" line each, what the 10.9 guest tier (release.yml's
#          on-mavericks-macos-tier) installs or unpacks, from the pins that name it: cmake (shipyard's
#          components/cmake/version: shipyard's pkg refuses to install without it), shipyard (SHIPYARD_VERSION, which
#          shipyard's install@v1 exports, else the installed shipyard's mavergreen.plist), clang22, drydock, python315
#          and cctools (components/<name>/version), the 10.9 and 11.3 SDKs (shipyard's sdk-pins.sh, which Recaulk takes
#          from the shipyard it pins; an SDK's version is its archive's sha256) and this run's Recaulk
#          (RECAULK_VERSION, else VERSION). A pin it cannot read, or one that says "latest", is an error: nothing here
#          floats.
#          sh build/guest-toolchain.sh --fetch DIR
#          Also fetches them into DIR, each verified against its release's SHA256SUMS (the SDKs against their pins),
#          and writes DIR/plan, the guest's install order: "pkg SHORT VERSION FILE" for a pkg installer installs and
#          "tree SHORT VERSION FILE" for the sdk10-9 product's tree (FILE relative to DIR). The SDK cache the tests'
#          fetch_sdk.sh calls read goes in DIR/sdk-cache.tgz and cctools (bin/nmedit, for recaulk_tools) in
#          DIR/cctools; RECAULK_PKG names this run's pkg, which DIR/plan installs last.
# spec: .superpowers/specs/2026-12-08-suite-speed-design.md "Where the release run is" -- the guest installs the exact
#       toolchain versions Recaulk pins, never "latest", so Renovate moves them, and installs them every run, which also
#       proves the packages install on 10.9
set -eu
SELF="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SELF/.." && pwd)"
. "$SELF/msc.sh"
. "$SHIPYARD_SCRIPTS/sdk-pins.sh"
die() { echo "guest-toolchain: $*" >&2; exit 1; }
FETCH=""
case "$#:${1:-}" in
  0:) ;;
  2:--fetch) FETCH="$2" ;;
  *) echo "usage: sh build/guest-toolchain.sh [--fetch DIR]" >&2; exit 2 ;;
esac

checked() {  # NAME VALUE: VALUE, unless it is empty, "latest" or more than one word
  case "$2" in
    ''|latest|*[!A-Za-z0-9._:+-]*) die "$1's pin is '$2', not one release" ;;
  esac
  printf '%s\n' "$2"
}
# platform: only the leading and trailing blanks of a pin file go; one inside ("1.0 2.0") leaves two words, refused above
filepin() { checked "$1" "$(sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$2" 2>/dev/null | grep . || :)"; }
shipyard_version() {
  if [ -n "${SHIPYARD_VERSION:-}" ]; then checked shipyard "$SHIPYARD_VERSION"; return; fi
  # platform: the pkg's and Linux's prefix alike: SHIPYARD_SCRIPTS is <prefix>/share/cmake/MavericksShipyard/scripts
  _p="$SHIPYARD_SCRIPTS/../../../../mavergreen.plist"
  checked shipyard "$(sed -n '/<key>version<\/key>/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' "$_p" 2>/dev/null || :)"
}
sdk_line() {  # ARCH: "<sdk product> sha256:<hex>" for that arch's pinned SDK
  _pin="$(shipyard_sdk_pin "$1")" || die "shipyard's sdk-pins.sh pins no $1 SDK"
  # shellcheck disable=SC2086  # the pin is four space-free words by construction (sdk-pins.sh)
  set -- $_pin
  _v="${4#MacOSX}"; _v="${_v%.sdk}"
  printf '%s sha256:%s\n' "$(shipyard_sdk_short "$_v")" "$(checked "$4" "$2")"
}
recaulk_version() {
  if [ -n "${RECAULK_VERSION:-}" ]; then checked recaulk "$RECAULK_VERSION"; return; fi
  filepin recaulk "$ROOT/VERSION"
}

CMAKE="$(filepin cmake "$SHIPYARD_SCRIPTS/../components/cmake/version")"
SHIPYARD="$(shipyard_version)"
CLANG22="$(filepin clang22 "$ROOT/components/clang22/version")"
DRYDOCK="$(filepin drydock "$ROOT/components/drydock/version")"
PYTHON="$(filepin python315 "$ROOT/components/python315/version")"
CCTOOLS="$(filepin cctools "$ROOT/components/cctools/version")"
RECAULK="$(recaulk_version)"
SDK109="$(sdk_line x86_64)"
SDK113="$(sdk_line arm64)"
lines="cmake $CMAKE
shipyard $SHIPYARD
$SDK109
$SDK113
clang22 $CLANG22
drydock $DRYDOCK
python315 $PYTHON
cctools $CCTOOLS
recaulk $RECAULK"
printf '%s\n' "$lines"
[ -n "$FETCH" ] || exit 0

# spec: build/guest-toolchain.sh header -- --fetch, below, also fetches what the lines above name
[ -n "${RECAULK_PKG:-}" ] && [ -f "$RECAULK_PKG" ] || die "--fetch needs RECAULK_PKG, this run's recaulk-$RECAULK.pkg"
mkdir -p "$FETCH"
D="$(cd "$FETCH" && pwd)"
[ ! -e "$D/plan" ] || die "$D already holds a plan; fetch into an empty directory"
W="$(mktemp -d "$D/.work.XXXXXX")"
mkdir -p "$D/pkgs"
plan="$W/plan"

# spec: README.md "Materializing an SDK view" -- the SDKs the tests' fetch_sdk.sh calls find in their cache, fetched
#       here, where xz unpacks them
MAVERICKS_SDK_CACHE="$W/sdk"
export MAVERICKS_SDK_CACHE
s109="$(MAVERICKS_SDK_SETTINGS_JSON='' sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh" --arch x86_64)"
s113="$(MAVERICKS_SDK_SETTINGS_JSON='' sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh" --arch arm64)"
# platform: the guest's tar is 10.9's bsdtar, which reads gzip; owners are root's, as installer would leave them
tar -czf "$D/sdk-cache.tgz" --owner=0 --group=0 -C "$MAVERICKS_SDK_CACHE" "${s109##*/}" "${s113##*/}"

# spec: shipyard scripts/install-products.sh linux_sdk -- sdk10-9, the product clang22's pkg requires, as shipyard lays it
#       down on Linux (the pinned SDK, its SDKSettings.json and its mavergreen.plist), from the SDK fetched above. Linux's
#       install of clang22 provisions it; that clang22 tree is not the guest's and is dropped.
r="$W/linux-root"
# spec: shipyard scripts/install-products.sh -- SUDO= installs as this user, so the scratch root holds nothing of root's and is removed below
SUDO='' INSTALL_PRODUCTS_HOST=linux MAVERGREEN_PKG_CACHE="$W/linux-cache" MAVERGREEN_TAR_CACHE="$W/linux-cache" \
  sh "$SHIPYARD_SCRIPTS/install-products.sh" --root "$r" "clang22@$CLANG22" >&2 \
  || die "install-products.sh could not lay down sdk10-9"
sdkp="${SDK109%% *}"
# spec: shipyard scripts/fetch_sdk.sh -- the pin's sha256 is the archive's, which fetch_sdk.sh verifies before it unpacks,
#       so the tie to the pin is made here: the tree's SDK is the verified unpacking above, byte for byte, but for the
#       SDKSettings.json shipyard adds. The guest cannot make it: 10.9 has no xz to unpack the archive again, and
#       re-hashing an unpacked tree has no pinned digest to compare with; the tree reaches it inside one gzip, unchanged.
# platform: GNU diff's --no-dereference compares a link as a link: the SDK's Ruby.framework headers hold a ruby -> .
#           link, a loop to a diff that follows it. --fetch runs on the Linux runner, whose diff is GNU's
diff -r --no-dereference -x SDKSettings.json "$s109" "$r/usr/local/mavergreen/$sdkp/SDKs/${s109##*/}" > /dev/null \
  || die "the $sdkp tree's SDK is not the pinned one fetch_sdk.sh verified ($s109)"
sver="$(sed -n '/<key>version<\/key>/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' "$r/usr/local/mavergreen/$sdkp/mavergreen.plist")"
[ -n "$sver" ] || die "the $sdkp tree has no version in its mavergreen.plist"
tar -czf "$D/$sdkp.tgz" --owner=0 --group=0 -C "$r/usr/local/mavergreen" "$sdkp"
printf 'tree %s %s %s.tgz\n' "$sdkp" "$sver" "$sdkp" > "$plan"

# spec: shipyard scripts/fetch_clang22.sh -- use the same verified siblings as the build.
pins="$(
  S="$SHIPYARD_SCRIPTS" P="$ROOT/components/clang22" V="$CLANG22"
  . "$S/mavericks_fetch.sh"
  . "$S/lib/clang22-siblings.sh"
  split_pins
)" || die "cannot read clang22 $CLANG22 siblings"
# shellcheck disable=SC2086  # split_pins accepts three version words only
set -- $pins
[ "$#" = 3 ] && [ "$1" = "$CLANG22" ] && [ "${2%-*}" = "${CLANG22%-*}" ] && [ "${3%-*}" = "${CLANG22%-*}" ] \
  || die "siblings do not match clang22 $CLANG22"
LLVM22=$2
LIBCXX22=$3

# spec: shipyard scripts/install-products.sh -- the pkgs and, first, everything each requires, resolved as every family
#       install resolves them: a pinned product at its tag, a require at the latest release meeting its floors. A dry
#       run on a scratch root fetches and verifies each pkg into MAVERGREEN_PKG_CACHE and prints the install order.
#       Show the Mac resolver only the verified SDK. Linux's other products cannot satisfy Mac requirements.
mkdir -p "$W/dry-root/usr/local/mavergreen"
mv "$r/usr/local/mavergreen/$sdkp" "$W/dry-root/usr/local/mavergreen/"
cache="$W/pkg-cache"
MAVERGREEN_PKG_CACHE="$cache" INSTALL_PRODUCTS_HOST=mac sh "$SHIPYARD_SCRIPTS/install-products.sh" --root "$W/dry-root" \
  --dry-run --pin "libcxx22@$LIBCXX22" --pin "llvm22@$LLVM22" \
  "cmake@$CMAKE" "shipyard@v$SHIPYARD" "drydock@v$DRYDOCK" "python315@$PYTHON" "clang22@$CLANG22" > "$W/dry-plan" \
  || die "install-products.sh could not resolve the guest's pkgs"
# spec: build/guest-toolchain.sh header -- a product Recaulk pins installs at its pin: a plan that resolves one to any
#       other version (a tag whose manifest says otherwise) fails here, before the guest could prove the wrong one
pinned_at() {
  case "$1" in
    cmake) printf '%s\n' "$CMAKE" ;; shipyard) printf '%s\n' "$SHIPYARD" ;;
    drydock) printf '%s\n' "$DRYDOCK" ;; python315) printf '%s\n' "$PYTHON" ;;
    llvm22) printf '%s\n' "$LLVM22" ;; libcxx22) printf '%s\n' "$LIBCXX22" ;;
    clang22) printf '%s\n' "$CLANG22" ;;
    *) return 1 ;;
  esac
}
for short in cmake shipyard drydock python315 libcxx22 llvm22 clang22; do
  awk -v s="$short" '$2 == s { n++ } END { exit n != 1 }' "$W/dry-plan" \
    || die "install-products.sh's plan does not install $short exactly once: $(tr '\n' ';' < "$W/dry-plan")"
done
while read -r act short ver; do
  if [ "$act" = keep ] && [ "$short" = "$sdkp" ] && [ "$ver" = "$sver" ]; then continue; fi
  [ "$act" = install ] || die "install-products.sh planned '$act $short $ver'; the guest only installs pkgs"
  if want="$(pinned_at "$short")"; then
    [ "$ver" = "$want" ] || die "install-products.sh resolved $short to $ver, but Recaulk pins $want"
  fi
  set -- "$cache"/*/*/*".pkg.$short."*.mavergreen.plist
  [ $# -eq 1 ] && [ -f "$1" ] || die "install-products.sh left $# pkgs for $short in $cache"
  pkg="${1%.$short.*.mavergreen.plist}"
  cp "$pkg" "$D/pkgs/"
  printf 'pkg %s %s pkgs/%s\n' "$short" "$ver" "${pkg##*/}" >> "$plan"
done < "$W/dry-plan"

cp "$RECAULK_PKG" "$D/pkgs/recaulk-$RECAULK.pkg"
printf 'pkg recaulk %s pkgs/recaulk-%s.pkg\n' "$RECAULK" "$RECAULK" >> "$plan"

# spec: build/lib.sh recaulk_tools -- every test that compiles takes nmedit from the pinned cctools, unpacked from its
#       Mac pkg here, where stevedore reads it
CCTOOLS_HOST=mac sh "$SHIPYARD_SCRIPTS/fetch_cctools.sh" "$ROOT/components/cctools" "$D/cctools" > /dev/null || die "could not fetch cctools $CCTOOLS"

mv "$plan" "$D/plan"
chmod -R u+w "$W" 2>/dev/null || :
rm -rf "$W"
echo "guest-toolchain: fetched into $D:" >&2
sed 's/^/  /' "$D/plan" >&2
