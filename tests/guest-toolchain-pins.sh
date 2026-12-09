#!/bin/sh
# platform: host-agnostic -- runs build/guest-toolchain.sh's printing half on a copy of the checkout's pins; fetches nothing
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

[ "$fail" = 0 ] && echo "guest-toolchain-pins: ok"
exit "$fail"
