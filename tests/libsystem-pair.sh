#!/bin/sh
# platform: host-agnostic -- nm and ar read the archives, and clang22's linker links x86_64 programs it never runs
# spec: README.md "The libSystem pair" -- librecaulk-libsystem.a and librecaulk-rest.a hold exactly librecaulk.a's
#       members, byte for byte, none in both; librecaulk-libsystem.a's are those defining a name 10.9's libSystem
#       exports; the pair links a program under -Wl,-all_load and -ObjC; a link naming librecaulk.a beside the pair
#       binds each override to the same member as one naming librecaulk.a beside a librecaulk-libsystem.a alone
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
. build/sdk-exports.sh
[ -n "${SDK:-}" ] || { echo "libsystem-pair: reads the 10.9 SDK's libSystem exports: pass SDK=<a 10.9 SDK>"; exit 77; }
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/libsystem-pair.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
L="$T/lib"
for a in librecaulk.a librecaulk-libsystem.a librecaulk-rest.a; do
  [ -f "$L/$a" ] || { echo "FAIL: no $L/$a"; exit 1; }
  mkdir -p "$D/x/$a"
  # platform: ar names members relative to the current directory, so each archive is read and extracted from its own
  (cd "$L" && "$AR" -t "$a") | grep -v '^__\.SYMDEF' > "$D/$a.members"
  (cd "$D/x/$a" && "$AR" -x "$L/$a") || exit 1
done

cat "$D/librecaulk-libsystem.a.members" "$D/librecaulk-rest.a.members" | LC_ALL=C sort > "$D/pair"
LC_ALL=C sort "$D/librecaulk.a.members" > "$D/whole"
cmp -s "$D/pair" "$D/whole" \
  || bad "partition: the pair's members are not exactly librecaulk.a's: $(diff "$D/whole" "$D/pair" | grep '^[<>]' | tr '\n' ' ')"
LC_ALL=C sort "$D/librecaulk-rest.a.members" > "$D/rest.sorted"
both="$(LC_ALL=C sort "$D/librecaulk-libsystem.a.members" | LC_ALL=C comm -12 - "$D/rest.sorted")"
[ -z "$both" ] || bad "disjoint: in both librecaulk-libsystem.a and librecaulk-rest.a: $(echo $both)"
for a in librecaulk-libsystem.a librecaulk-rest.a; do
  while IFS= read -r m; do
    cmp -s "$D/x/$a/$m" "$D/x/librecaulk.a/$m" || bad "same-bytes: $a's $m differs from librecaulk.a's"
  done < "$D/$a.members"
done

sdk_libsystem_exports "$SDK" > "$D/libsystem-exports"
[ "$(wc -l < "$D/libsystem-exports" | tr -d ' ')" -gt 1000 ] || { echo "FAIL: could not read the 10.9 SDK's libSystem exports"; exit 1; }
# platform: llvm-nm's --just-symbol-name prints every exported name, indirect ones included, so it reads the same
#           libraries independently of sdk_libsystem_exports' parse
if "$NM" -gU --just-symbol-name "$SDK/usr/lib/libSystem.B.dylib" > /dev/null 2>&1; then
  "$NM" -gU --just-symbol-name "$SDK/usr/lib/libSystem.B.dylib" "$SDK"/usr/lib/system/*.dylib \
    | grep -v -e '^$' -e ':$' | LC_ALL=C sort -u > "$D/libsystem-exports.nm"
  cmp -s "$D/libsystem-exports" "$D/libsystem-exports.nm" \
    || bad "exports: sdk_libsystem_exports differs from llvm-nm --just-symbol-name: $(diff "$D/libsystem-exports.nm" "$D/libsystem-exports" | grep '^[<>]' | head -5 | tr '\n' ' ')"
fi
(cd "$L" && "$NM" -gU -A librecaulk.a) \
  | awk 'NF >= 3 { m = $1; sub(/^.*\.a:/, "", m); sub(/:$/, "", m); print m, $NF }' \
  | awk 'NR == FNR { sys[$1] = 1; next } ($2 in sys) { print }' "$D/libsystem-exports" - | LC_ALL=C sort -u > "$D/overrides"
awk '{ print $1 }' "$D/overrides" | LC_ALL=C sort -u > "$D/want-members"
LC_ALL=C sort "$D/librecaulk-libsystem.a.members" > "$D/got-members"
cmp -s "$D/want-members" "$D/got-members" \
  || bad "criterion: librecaulk-libsystem.a holds $(tr '\n' ' ' < "$D/got-members"), not the members defining a libSystem name: $(tr '\n' ' ' < "$D/want-members")"
awk '{ print $2 }' "$D/overrides" | LC_ALL=C sort -u > "$D/want-names"
cmp -s "$D/want-names" "$T/share/recaulk/libsystem-overrides.txt" \
  || bad "names: share/recaulk/libsystem-overrides.txt is not the libSystem names librecaulk-libsystem.a defines"
grep -qx _pthread_get_stacksize_np "$D/want-names" || bad "names: no member overrides _pthread_get_stacksize_np"

# spec: README.md "The libSystem pair" -- clang22's cfgs put librecaulk-libsystem.a ahead of a program's inputs and
#       librecaulk-rest.a at their tail
printf 'int main(void) { return 0; }\n' > "$D/m.c"
"$CC" $FLAGS -c "$D/m.c" -o "$D/m.o"
for opt in -Wl,-all_load -ObjC; do
  "$CC" $FLAGS "$L/librecaulk-libsystem.a" "$D/m.o" "$L/librecaulk-rest.a" $ARCHIVE_LIBS $opt -o "$D/m" > "$D/link.log" 2>&1 \
    || bad "pair-links: the pair does not link a program under $opt: $(grep -m3 -e error -e duplicate "$D/link.log" | tr '\n' ' ')"
done
# spec: README.md "The libSystem pair" -- naming librecaulk.a beside the pair duplicates every librecaulk-libsystem.a member under -all_load
if "$CC" $FLAGS "$L/librecaulk-libsystem.a" "$D/m.o" "$L/librecaulk.a" "$L/librecaulk-rest.a" $ARCHIVE_LIBS -Wl,-all_load -o "$D/m" > "$D/link.log" 2>&1; then
  bad "both-all-load: librecaulk.a beside the pair linked under -all_load; the README says it duplicates"
fi
grep -q 'duplicate symbol' "$D/link.log" || bad "both-all-load: the failure was not duplicate symbols: $(head -3 "$D/link.log" | tr '\n' ' ')"

# spec: README.md "The libSystem pair" -- with no -all_load, a link naming librecaulk.a beside the pair binds each
#       override where the link it replaces did: librecaulk-libsystem.a ahead, librecaulk.a, then librecaulk.a again
i=0
while read -r s; do
  i=$((i + 1))
  printf 'extern char s%d __asm__("%s");\n' "$i" "$s"
done < "$D/want-names" > "$D/refs.c"
{
  printf 'void *refs[] = {'
  n=1; while [ "$n" -le "$i" ]; do printf ' &s%d,' "$n"; n=$((n + 1)); done
  printf ' 0 };\nint main(void) { return refs[0] != 0; }\n'
} >> "$D/refs.c"
"$CC" $FLAGS -c "$D/refs.c" -o "$D/refs.o"
bound() {
  "$CC" $FLAGS "$@" $ARCHIVE_LIBS -Wl,-map,"$D/map" -o "$D/refs" > "$D/link.log" 2>&1 \
    || { bad "binding: a link of the references failed: $(grep -m3 error "$D/link.log" | tr '\n' ' ')"; return 1; }
  # platform: ld64.lld's map numbers each input "[  N] path" under "# Object files:" and names it the same way on each
  #           "0xADDR 0xSIZE [  N] name" line under "# Symbols:", except a C string's, "[  N] literal string: TEXT",
  #           whose last word can spell a symbol (MacPorts 1.6.0's "lookup failed for _sysconf")
  awk 'function idx(l) { match(l, /\[ *[0-9]+\]/); x = substr(l, RSTART + 1, RLENGTH - 2); gsub(/ /, "", x); return x }
       /^# Object files:/ { o = 1; next } /^# Symbols:/ { o = 0; s = 1; next } /^# / { o = 0 }
       o && /^\[/ { k = idx($0); p = substr($0, RSTART + RLENGTH); sub(/^ +/, "", p); f[k] = p }
       s && /^0x/ && !/\] literal string: / { print $NF, f[idx($0)] }' "$D/map" \
    | awk 'NR == FNR { w[$1] = 1; next } ($1 in w) { m = $2; sub(/^.*\//, "", m); print $1, m }' "$D/want-names" - \
    | LC_ALL=C sort
}
# platform: -lSystem ahead of the program's inputs, as rustc's link names it, is the case the pair's order exists for
bound "$L/librecaulk-libsystem.a" -lSystem "$D/refs.o" "$L/librecaulk.a" "$L/librecaulk.a" > "$D/before" || :
bound "$L/librecaulk-libsystem.a" -lSystem "$D/refs.o" "$L/librecaulk.a" "$L/librecaulk-rest.a" > "$D/after" || :
[ "$(wc -l < "$D/before" | tr -d ' ')" = "$i" ] || bad "binding: the map names $(wc -l < "$D/before" | tr -d ' ') of the $i overrides"
cmp -s "$D/before" "$D/after" || bad "binding: an override binds to another member: $(diff "$D/before" "$D/after" | grep '^[<>]' | head -5 | tr '\n' ' ')"
awk '$2 !~ /^librecaulk-libsystem\.a\(/' "$D/before" | grep . > "$D/outside" && bad "binding: overrides bound outside librecaulk-libsystem.a: $(tr '\n' ' ' < "$D/outside")"

[ "$fail" = 0 ] && echo "libsystem-pair OK: $(wc -l < "$D/got-members" | tr -d ' ') members, $i names"
exit $fail
