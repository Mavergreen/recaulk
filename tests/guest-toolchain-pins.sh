#!/bin/sh
# platform: host-agnostic -- checks pins and the guest plan with stand-ins. No downloads or installation
# spec: build/guest-toolchain.sh header -- the guest tier installs what Recaulk pins and nothing floats: a pin that is
#       empty, "latest" or more than one word is refused, whether it is a pin file or SHIPYARD_VERSION / RECAULK_VERSION,
#       and a good set prints one "<product> <version>" line per package
set -eu
cd "$(dirname "$0")/.."
. build/msc.sh
fail=0
bad() { echo "FAIL: $*"; fail=1; }
d="$(mktemp -d "${TMPDIR:-/tmp}/guest-toolchain-pins.XXXXXX")"
trap 'rm -rf "${d:?}"' EXIT
# spec: tests/guest-toolchain-pins.sh header -- a copy, so no case edits the checkout's own pins
mkdir -p "$d/r/build"
cp build/guest-toolchain.sh build/msc.sh "$d/r/build/"
cp -R components "$d/r/"
G="$d/r/build/guest-toolchain.sh"
run() { SHIPYARD_VERSION="${SV-1.0.1}" RECAULK_VERSION="${RV-20261209.1}" sh "$G" > "$d/out" 2>&1 && rc=0 || rc=$?; }
reset() { rm -rf "$d/r/components"; cp -R components "$d/r/"; }

run
[ "$rc" = 0 ] || { bad "the checkout's own pins were refused ($rc)"; cat "$d/out"; }
for p in cmake shipyard sdk10-9 sdk11-3 clang22 drydock python315 cctools recaulk; do
  [ "$(awk -v p="$p" '$1 == p && NF == 2' "$d/out" | wc -l | tr -d ' ')" = 1 ] || bad "no one '$p <version>' line"
done
! grep -qw latest "$d/out" || bad "a line says latest"

for pin in clang22 drydock python315 cctools; do
  for v in latest '' '1.0 2.0'; do
    reset
    printf '%s\n' "$v" > "$d/r/components/$pin/version"
    run
    [ "$rc" != 0 ] && grep -q "pin is" "$d/out" || bad "components/$pin/version '$v' was not refused: $(cat "$d/out")"
  done
done
reset
for v in latest '1.0 2.0'; do
  SV="$v" run
  [ "$rc" != 0 ] || bad "SHIPYARD_VERSION '$v' was not refused"
  RV="$v" run
  [ "$rc" != 0 ] || bad "RECAULK_VERSION '$v' was not refused"
done

# Exercise --fetch with a Linux SDK and a Mac compiler that needs two sibling packages.
# The Mac resolver must see the SDK alone, even if Linux installed the siblings too.
mkdir -p "$d/bin" "$d/yard/scripts/lib" "$d/yard/components/cmake"
echo 1 > "$d/yard/components/cmake/version"
echo 'shipyard_sdk_pin() { echo "url hash name MacOSX10.9.sdk"; }
shipyard_sdk_short() { echo sdk10-9; }' > "$d/yard/scripts/sdk-pins.sh"
echo 'mkdir -p "$MAVERICKS_SDK_CACHE/MacOSX10.9.sdk"; echo "$MAVERICKS_SDK_CACHE/MacOSX10.9.sdk"' > "$d/yard/scripts/fetch_sdk.sh"
echo 'exit 0' > "$d/yard/scripts/fetch_cctools.sh"
touch "$d/yard/scripts/mavericks_fetch.sh"
echo 'split_pins() { echo "$pin $llvm $runtime"; }' > "$d/yard/scripts/lib/clang22-siblings.sh"
for cmd in tar diff; do
  printf '#!/bin/sh\nexit 0\n' > "$d/bin/$cmd"
  chmod +x "$d/bin/$cmd"
done
cat > "$d/yard/scripts/install-products.sh" <<'EOF'
set -eu
[ "$1" = --root ]
root="$2/usr/local/mavergreen"
shift 2
if [ "$INSTALL_PRODUCTS_HOST" = linux ]; then
  mkdir -p "$root/sdk10-9/SDKs/MacOSX10.9.sdk" "$root/llvm22"
  touch "$root/sdk10-9/SDKs/MacOSX10.9.sdk/SDKSettings.json"
  printf '<key>version</key>\n<string>1</string>\n' > "$root/sdk10-9/mavergreen.plist"
  exit
fi
pkg() {
  cache="$MAVERGREEN_PKG_CACHE/repo/$2"
  mkdir -p "$cache"
  touch "$cache/$1.pkg" "$cache/$1.pkg.$1.hash.mavergreen.plist"
  echo "install $1 $2"
}
[ "$INSTALL_PRODUCTS_HOST" = mac ]
[ "$1" = --dry-run ] && [ "$2" = --pin ] && [ "$3" = "libcxx22@$runtime" ] || exit 1
[ "$4" = --pin ] && [ "$5" = "llvm22@$llvm" ] || exit 1
shift 5
while [ "$#" -gt 0 ]; do
  case "$1" in
    clang22@*)
      [ "$1" = "clang22@$pin" ] || exit 1
      [ -f "$root/sdk10-9/mavergreen.plist" ] && [ ! -e "$root/llvm22" ] || exit 1
      echo "keep sdk10-9 $sdk"
      pkg libcxx22 "$libcxx"
      pkg llvm22 "$llvm"
      pkg clang22 "$compiler" ;;
    *) ver=${1#*@}; pkg "${1%@*}" "${ver#v}" ;;
  esac
  shift
done
EOF
touch "$d/recaulk.pkg"
fetch() {
  PATH="$d/bin:$PATH" SHIPYARD_SCRIPTS="$d/yard/scripts" SHIPYARD_VERSION=1 RECAULK_VERSION=2 \
    RECAULK_PKG="$d/recaulk.pkg" pin="$pin" sdk="$1" compiler="$2" libcxx="${4:-$runtime}" sh "$G" --fetch "$d/$3" > "$d/out" 2>&1
}
pin=$(cat "$d/r/components/clang22/version")
runtime="${pin%-*}-mavericks.17"
llvm="${pin%-*}-mavericks.7"
export runtime llvm
fetch 1 "$pin" good || { cat "$d/out"; exit 1; }
got=$(awk '{print $2}' "$d/good/plan" | xargs)
[ "$got" = 'sdk10-9 cmake shipyard drydock python315 libcxx22 llvm22 clang22 recaulk' ] || bad "guest order: $got"
for name in libcxx22 llvm22 clang22; do
  [ -f "$d/good/pkgs/$name.pkg" ] || bad "missing $name package"
done
if fetch 2 "$pin" stale; then bad "accepted a different SDK"; fi
if fetch 1 wrong mismatch; then bad "accepted a different compiler"; fi
if fetch 1 "$pin" mismatch-lib wrong; then bad "accepted a different libcxx22"; fi
fetch 1 "$pin" stale || { bad "retry in the failed fetch directory"; cat "$d/out"; }

[ "$fail" = 0 ] && echo "guest-toolchain-pins: ok"
exit "$fail"
