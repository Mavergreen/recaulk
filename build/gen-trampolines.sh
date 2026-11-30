#!/bin/sh
# platform: host-agnostic
set -eu
SELF="$(cd "$(dirname "$0")" && pwd)"
# spec: build/build-tree.sh -- build-tree.sh hands over CC, TARGET_FLAGS (with -arch), SDK and RECAULK_ARCH; run alone, as
#       tests do, this uses clang22 for x86_64 and the release's SDK
if [ -n "${RECAULK_TREE_BUILD:-}" ]; then
  . "$SELF/tree-lib.sh"
else
  . "$SELF/lib.sh"
fi
[ $# -eq 2 ] || { echo "usage: sh build/gen-trampolines.sh SYMLIST OUTDIR -- writes OUTDIR/fwd-<i>.o per name, OUTDIR/fwd-resolve.o and OUTDIR/symbols.txt" >&2; exit 2; }
symlist="$1"; out="$2"
[ -s "$symlist" ] || { echo "gen-trampolines: $symlist is empty or missing" >&2; exit 1; }
if [ -z "${RECAULK_TREE_BUILD:-}" ]; then
  if [ -z "${SDK:-}" ]; then
    SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
  fi
  recaulk_tools
  RECAULK_ARCH=x86_64
  TARGET_FLAGS="$TARGET_FLAGS -arch $RECAULK_ARCH"
fi
tmpl="$SELF/trampoline-${RECAULK_ARCH:?}.s.in"
[ -f "$tmpl" ] || { echo "gen-trampolines: no trampoline template for $RECAULK_ARCH ($tmpl)" >&2; exit 1; }
mkdir -p "$out"
list="$(mktemp "$out/.symbols.XXXXXX")"
trap 'rm -f "$list"' EXIT
cp "$symlist" "$list"
rm -f "$out"/fwd-*.s "$out"/fwd-*.o

i=0
while IFS= read -r sym; do
  [ -n "$sym" ] || continue
  n="${sym#_}"
  [ "_$n" = "$sym" ] || { echo "gen-trampolines: $sym in $symlist is not a Mach-O name (no leading _)" >&2; exit 1; }
  case "$n" in
    *[!A-Za-z0-9_\$.]*) echo "gen-trampolines: $sym holds a character the generated assembly cannot carry" >&2; exit 1 ;;
  esac
  i=$((i + 1))
  s="$out/fwd-$i.s"
  # spec: https://github.com/Mavergreen/recaulk/issues/36 -- the template is per arch, outside this script, for the arches the pipeline adds
  sed -e "s/@N@/$n/g" "$tmpl" > "$s"
  recaulk_cc -c "$s" -o "$out/fwd-$i.o"
done < "$list"

recaulk_cc -Os -fPIC -Wall -c "$MAVERICKS_ROOT/src/forward/resolve.c" -o "$out/fwd-resolve.o"
mv -f "$list" "$out/symbols.txt"
