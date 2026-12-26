#!/bin/sh
# platform: host-agnostic -- clang22 builds it for 10.9 on any host; the host's own compiler builds what runs, except on 10.9
# spec: electron/content/grammar.md "The recorded set" -- electron/runtime/content is C that a loader can link: x86_64 for
#       10.9, with only the C library. It agrees with the Python reference on the reference's own cases and on 20,000
#       random creations, and its readers stay inside their blocks on every truncation of a receipt
#   usage: sh tests/electron/accept-c.sh
set -eu
cd "$(dirname "$0")/../.."
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to run the reference"; exit 1; }
S=electron/runtime/content
T=electron/tests/content
D="$(mktemp -d "${TMPDIR:-/tmp}/accept-c.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
fail=0
bad() { echo "FAIL: $*"; fail=1; }

python3 -B "$S/embed-content.py" electron/content/I1-C0 "$D/embedded.c"
set -- -std=c11 -g -O1 "-I$S" "$S"/*.c "$D/embedded.c" "$T/accept_cli.c"

CL="$(sh build/fetch-clang22.sh)"
. build/msc.sh
SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
"$CL/bin/clang" -isysroot "$SDK" -Wall -Wextra -Wshadow -Wconversion -Werror "$@" -o "$D/mavericks"
[ "$("$CL/bin/llvm-lipo" -info "$D/mavericks" | sed -n 's/.*: //p' | xargs)" = x86_64 ] || bad "clang22's build is not x86_64 only"
"$CL/bin/llvm-otool" -l "$D/mavericks" > "$D/load"
floor="$(awk '$1 == "cmd" { min = ($2 == "LC_VERSION_MIN_MACOSX") } min && $1 == "version" { print $2 }' "$D/load")"
[ "$floor" = 10.9 ] || bad "its LC_VERSION_MIN_MACOSX is '$floor', not 10.9"
loads="$(awk '$1 == "cmd" { dylib = ($2 ~ /_DYLIB$/) } dylib && $1 == "name" { print $2 }' "$D/load" | xargs)"
[ "$loads" = /usr/lib/libSystem.B.dylib ] || bad "it loads $loads, not libSystem alone"

if [ "$(uname -s)" = Darwin ] && [ "$(uname -r | cut -d. -f1)" = 13 ]; then
  # platform: clang22 22.1.8 has no AddressSanitizer runtime for 10.9, and Apple's clang 6.0 has no -fsanitize=address:
  #           there undefined behaviour traps, and Guard Malloc puts each block of the receipt's tests at the end of a page
  echo "accept-c: no AddressSanitizer on 10.9; Guard Malloc and UndefinedBehaviorSanitizer's traps instead"
  "$CL/bin/clang" -isysroot "$SDK" -fsanitize=undefined -fsanitize-trap=undefined "$@" -o "$D/accept_cli"
  [ -f /usr/lib/libgmalloc.dylib ] || bad "no /usr/lib/libgmalloc.dylib"
  # platform: Guard Malloc greets on standard error
  printf '#!/bin/sh\nMALLOC_STRICT_SIZE=1 DYLD_INSERT_LIBRARIES=/usr/lib/libgmalloc.dylib exec "%s" 2>/dev/null\n' "$D/accept_cli" > "$D/guarded"
  chmod +x "$D/guarded"
  guarded="$D/guarded"
else
  cc -fsanitize=address,undefined -fno-sanitize-recover=all "$@" -pthread -o "$D/accept_cli"
  guarded="$D/accept_cli"
fi

# spec: electron/runtime/content/EHJSON.h -- what watches the readers must see a read one byte past a block
printf '#include <stdlib.h>\nint main(int n, char **v) { (void)v; volatile char *p = malloc(31); p[0] = 1; return p[30 + n] & 0; }\n' > "$D/past.c"
if [ "$guarded" = "$D/guarded" ]; then
  "$CL/bin/clang" -isysroot "$SDK" "$D/past.c" -o "$D/past"
  ! (MALLOC_STRICT_SIZE=1 DYLD_INSERT_LIBRARIES=/usr/lib/libgmalloc.dylib "$D/past") >/dev/null 2>&1 || bad "Guard Malloc sees no read past a block"
else
  cc -fsanitize=address "$D/past.c" -o "$D/past"
  ! "$D/past" >/dev/null 2>&1 || bad "AddressSanitizer sees no read past a block"
fi

pids=
run() { # NAME PROGRAM SHARD TestCase...
  name=$1; program=$2; shard=$3; shift 3
  ACCEPT_CLI="$program" SHARD="$shard" python3 -B "$T/test_accept_c.py" "$@" > "$D/$name.log" 2>&1 &
  pids="$pids $name:$!"
}
run readers "$guarded" 1/1 Receipt
run content "$D/accept_cli" 1/1 JSON Content State
run reference "$D/accept_cli" 1/1 Reference
for n in 1 2 3 4; do run "random-$n" "$D/accept_cli" "$n/4" Random; done
for p in $pids; do
  if wait "${p#*:}"; then sed "s/^/${p%:*}: /" "$D/${p%:*}.log" | grep -e 'requests of the C' -e 'random creations' -e ': Ran ' || :
  else bad "${p%:*}"; cat "$D/${p%:*}.log"; fi
done
[ "$fail" = 0 ] || exit 1
echo 'accept-c OK'
