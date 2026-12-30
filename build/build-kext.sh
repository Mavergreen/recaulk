#!/bin/sh
# platform: host-agnostic
# spec: README.md "The kernel back-fill kext"
# usage: VERSION=YYYYMMDD.N sh build/build-kext.sh OUT
#   OUT/obj/*.o, OUT/RecaulkKPI.kext: built by shipyard's build-kext.sh, whose header says how. This names what is ours: the
#   sources, the pinned clang22 and cctools, and SDK when set.
#   For the tests: KEXT_SRC (default src/kext) and KEXT_NAME (default RecaulkKPI) build another kext the same way,
#   and KEXT_CFLAGS adds defines (the 10.9 tests' gate and kernel-file variants), split at spaces.
set -eu
SELF="$(cd "$(dirname "$0")" && pwd)"
. "$SELF/lib.sh"
OUT="${1:?usage: VERSION=YYYYMMDD.N sh build/build-kext.sh OUT}"
: "${VERSION:?build-kext: VERSION (YYYYMMDD.N) required}"
recaulk_tools
cctools="$(sh "$SHIPYARD_SCRIPTS/fetch_cctools.sh" "$MAVERICKS_ROOT/components/cctools" "$OUT/tools/cctools")"
sh "$SHIPYARD_SCRIPTS/build-kext.sh" --name "${KEXT_NAME:-RecaulkKPI}" --src "${KEXT_SRC:-$MAVERICKS_ROOT/src/kext}" \
  --include "$MAVERICKS_ROOT/src/kext" --version "$VERSION" --version-macro RECAULK_KPI_VERSION \
  --clang22 "$CL" --cctools "$cctools" ${SDK:+--sdk "$SDK"} "$OUT" -- ${KEXT_CFLAGS:-}

# spec: docs/kernel-patch-library.md "Resolver lifetime" -- check the actual linked worker, including compiler epilogues
case "${KEXT_NAME:-RecaulkKPI}" in
  RecaulkKPI) worker=_resolve_thread ;;
  RecaulkPatch) worker=_kp_resolve_thread ;;
  *) exit 0 ;;
esac
name="${KEXT_NAME:-RecaulkKPI}"
"$OTOOL" -tvV "$OUT/$name.kext/Contents/MacOS/$name" > "$OUT/worker-disassembly.txt"
LC_ALL=C awk -v worker="$worker" -f "$SELF/check-resolver.awk" "$OUT/worker-disassembly.txt"
