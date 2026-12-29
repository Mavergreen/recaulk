#!/bin/sh
# platform: host-agnostic -- compiles bytes to an x86_64 object and disassembles it with clang22's llvm-objdump; runs nothing
# spec: docs/kernel-patch-library.md -- KP_ONE_INSN's promise for the test kext's plans: a thread stopped before any old
#       instruction resumes at a new one, and, since these plans are restored, the reverse. The library compares the old bytes
#       with the kernel's when it writes, so the plan's own bytes are what to disassemble.
set -eu
cd "$(dirname "$0")/.."
. build/lib.sh
recaulk_tools
D="$(mktemp -d "${TMPDIR:-/tmp}/kpatch-insn.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }
"$CC" $TARGET_FLAGS -arch x86_64 -Wall -Wextra -Werror -ffreestanding -c tests/c/kpatch_insn.c -o "$D/insn.o"
"$CL/bin/llvm-objdump" -d "$D/insn.o" > "$D/all"
# spec: docs/kernel-patch-library.md "Tests" -- starts SYMBOL: the offsets, in SYMBOL, at which an instruction starts, up to one its bytes cut short
starts() {
  perl -ne 'if (/^([0-9a-f]+) <(\w+)>:/) { $on = $2 eq "_'"$1"'"; $base = hex $1; next }
    next unless $on; /<unknown>/ and exit; /^\s*([0-9a-f]+):/ and print hex($1) - $base, "\n"' "$D/all" | LC_ALL=C sort
}
# spec: docs/kernel-patch-library.md "Tests" -- lost FROM TO: the starts of FROM that TO does not have
lost() { starts "$1" > "$D/from"; starts "$2" > "$D/to"; [ -s "$D/from" ] && [ -s "$D/to" ] || { echo unread; return; }; LC_ALL=C comm -23 "$D/from" "$D/to" | tr '\n' ' '; }
for s in attach call result; do
  l="$(lost old_$s new_$s)"; [ -z "$l" ] || bad "$s: applied, a thread could resume inside an instruction, at +$l"
  l="$(lost new_$s old_$s)"; [ -z "$l" ] || bad "$s: restored, a thread could resume inside an instruction, at +$l"
done
# spec: docs/kernel-patch-library.md "Tests" -- what this must catch
l="$(lost old_bad_reverse new_bad_reverse)"; [ -z "$l" ] || bad "the control for restoring is wrong when applied too: +$l"
l="$(lost new_bad_reverse old_bad_reverse)"; [ "$l" = "5 " ] || bad "a call whose return address the old bytes lack went unseen ('$l')"
l="$(lost old_bad_forward new_bad_forward)"; [ "$l" = "1 4 " ] || bad "a write over three instructions went unseen ('$l')"
[ "$fail" = 0 ] && echo "kpatch-insn OK"
exit $fail
