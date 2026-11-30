#!/bin/sh
# platform: host-agnostic -- builds librecaulk.a and reads it with clang22's llvm-ar
# spec: README.md "Tests" -- a build from a build tree and an SDK whose paths hold a space gives the same
#       members as one from space-free paths (PR #31): no member name is an archive path, and no member is missing.
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/.."
. build/lib.sh

d="$(mktemp -d "${TMPDIR:-/tmp}/spaced-paths.XXXXXX")"
trap 'rm -rf "${d:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }

sdk="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
mkdir -p "$d/sdk dir"
ln -s "$sdk" "$d/sdk dir/SDK"
recaulk_tools

SDK="$d/sdk dir/SDK" RECAULK_BUILD="$d/build dir" sh build/build-lib.sh \
  || { echo "FAIL: build-lib.sh failed with a space in the build tree and the SDK path"; exit 1; }
SDK="$sdk" RECAULK_BUILD="$d/plain" sh build/build-lib.sh \
  || { echo "FAIL: build-lib.sh failed with space-free paths"; exit 1; }

rel=stage/usr/local/mavergreen/recaulk
sp="$d/build dir/$rel"
pl="$d/plain/$rel"
[ -d "$sp" ] || { echo "FAIL: no stage at $sp"; exit 1; }

# spec: tests/spaced-paths.sh header -- every member name is a bare mp-/recaulk- name, never a path
while read -r m s; do
  case "$m" in \#*|'') continue ;; esac
  case "$m" in
    mp-*|recaulk-*) case "$m" in */*|*' '*) bad "system-overrides.txt member '$m' holds a path" ;; esac ;;
    *) bad "system-overrides.txt member '$m' (for $s) is not mp-* or recaulk-*" ;;
  esac
done < "$sp/share/recaulk/system-overrides.txt"
[ "$(grep -vc '^#' "$sp/share/recaulk/system-overrides.txt")" -gt 0 ] \
  || bad "system-overrides.txt lists no member, so what it names was not read"

"$AR" t "$sp/lib/librecaulk.a" > "$d/spaced.members"
"$AR" t "$pl/lib/librecaulk.a" > "$d/plain.members"
[ -s "$d/plain.members" ] || bad "the space-free librecaulk.a has no members"
cmp -s "$d/spaced.members" "$d/plain.members" \
  || { bad "librecaulk.a members differ between a spaced and a space-free build"; diff "$d/plain.members" "$d/spaced.members" | head -20; }
cmp -s "$sp/share/recaulk/system-overrides.txt" "$pl/share/recaulk/system-overrides.txt" \
  || bad "system-overrides.txt differs between a spaced and a space-free build"

# spec: README.md "Tests" -- a CC or RECAULK_RENAME_MAPS value split at a space would leave every object unrenamed:
#       the spaced build's librecaulk.a must still define impl-renamed text symbols (the forwarding members only reference them)
"$NM" -g "$sp/lib/librecaulk.a" 2>/dev/null \
  | awk '$2 == "T" && $3 ~ /^___recaulk_impl_/ && $3 !~ /\.eh$/ { f = 1 } END { exit !f }' \
  || bad "the spaced build's librecaulk.a defines no ___recaulk_impl_ text symbol, so its objects were not renamed"

[ "$fail" = 0 ] && echo "PASS: spaced-paths"
exit "$fail"
