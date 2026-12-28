#!/bin/sh
# platform: host-agnostic -- clang22 builds it for 10.9 on any host; the host's own compiler builds what runs, except on 10.9
# spec: electron/content/grammar.md "The recorded set" -- electron/runtime/content is C that a loader can link: x86_64 for
#       10.9, with only the C library. It agrees with the Python reference on the reference's own cases, on 20,000
#       random creations, on 12,000 damaged receipts, on 12,000 with edits, on 6,000 sets of installed Nodes, on 6,000
#       payloads with links and on 2,000 popups and guests twice, and its readers stay inside their blocks on every
#       truncation of a receipt
#   usage: sh tests/electron/accept-c.sh
set -eu
cd "$(dirname "$0")/../.."
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to run the reference"; exit 1; }
S=electron/runtime/content
T=electron/tests/content
X=electron/content/schemas
D="$(mktemp -d "${TMPDIR:-/tmp}/accept-c.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
trap 'exit 1' HUP INT TERM
fail=0
bad() { echo "FAIL: $*"; fail=1; }

python3 -B "$S/embed-content.py" electron/content/I1-C0 "$D/embedded.c"
python3 -B "$S/embed-names.py" "$X/hfs-names.json" "$S/nfc-names.json" "$D/names.c"
set -- "requirements=$X/requirements-schema.json" "vocabulary=$X/vocabulary-schema.json"
python3 -B "$S/embed-schema.py" "$D/schema.c" "receipt=$X/receipt-schema.json" "$@"
# spec: electron/content/schemas/receipt-schema.json, limits -- a receipt at the real ones needs about 400 MB.
#       These just hold the content, which is read within them too
python3 -B -c 'import json, sys
x = json.load(open(sys.argv[1]))
x["limits"].update(bytes=1000000, values=30000)
json.dump(x, open(sys.argv[2], "w"))' "$X/receipt-schema.json" "$D/small.json"
mkdir "$D/small"
python3 -B "$S/embed-schema.py" "$D/small/schema.c" "receipt=$D/small.json" "$@"
set -- -std=c11 -g -O1 "-I$S" "$S"/*.c "$D/embedded.c" "$D/names.c" "$T/accept_cli.c"

CL="$(sh build/fetch-clang22.sh)"
. build/msc.sh
SDK="$(sh "$SHIPYARD_SCRIPTS/fetch_sdk.sh")"
"$CL/bin/clang" -isysroot "$SDK" -Wall -Wextra -Wshadow -Wconversion -Werror -Wl,-dead_strip "$@" "$D/schema.c" -o "$D/mavericks"
[ "$("$CL/bin/llvm-lipo" -info "$D/mavericks" | sed -n 's/.*: //p' | xargs)" = x86_64 ] || bad "clang22's build is not x86_64 only"
"$CL/bin/llvm-otool" -l "$D/mavericks" > "$D/load"
floor="$(awk '$1 == "cmd" { min = ($2 == "LC_VERSION_MIN_MACOSX") } min && $1 == "version" { print $2 }' "$D/load")"
[ "$floor" = 10.9 ] || bad "its LC_VERSION_MIN_MACOSX is '$floor', not 10.9"
loads="$(awk '$1 == "cmd" { dylib = ($2 ~ /_DYLIB$/) } dylib && $1 == "name" { print $2 }' "$D/load" | xargs)"
[ "$loads" = /usr/lib/libSystem.B.dylib ] || bad "it loads $loads, not libSystem alone"
# spec: README.md "Licences" -- the notice of the HFS+ tables stays where nothing refers to it
grep -q __recaulk_apsl "$D/load" && grep -aq 'contains Covered Code from hfs/hfscommon/Unicode/UCStringCompareData.h' "$D/mavericks" ||
  bad "clang22's build has lost the APSL notice of the HFS+ tables"

if [ "$(uname -s)" = Darwin ] && [ "$(uname -r | cut -d. -f1)" = 13 ]; then
  # platform: clang22 22.1.8 has no AddressSanitizer runtime for 10.9, and Apple's clang 6.0 has no -fsanitize=address:
  #           there undefined behaviour traps, and Guard Malloc puts each block of the readers' tests at the end of a page
  echo "accept-c: no AddressSanitizer on 10.9; Guard Malloc and UndefinedBehaviorSanitizer's traps instead"
  "$CL/bin/clang" -isysroot "$SDK" -fsanitize=undefined -fsanitize-trap=undefined "$@" "$D/schema.c" -o "$D/accept_cli"
  "$CL/bin/clang" -isysroot "$SDK" -DEHJSONTestBytes=1000000 -DEHJSONTestValues=30000 "$@" "$D/small/schema.c" -o "$D/small/accept_cli"
  [ -f /usr/lib/libgmalloc.dylib ] || bad "no /usr/lib/libgmalloc.dylib"
  # platform: Guard Malloc greets on standard error
  printf '#!/bin/sh\nMALLOC_STRICT_SIZE=1 DYLD_INSERT_LIBRARIES=/usr/lib/libgmalloc.dylib exec "%s" "$@" 2>/dev/null\n' "$D/accept_cli" > "$D/guarded"
  chmod +x "$D/guarded"
  guarded="$D/guarded"
else
  cc -fsanitize=address,undefined -fno-sanitize-recover=all "$@" "$D/schema.c" -pthread -o "$D/accept_cli"
  cc -DEHJSONTestBytes=1000000 -DEHJSONTestValues=30000 "$@" "$D/small/schema.c" -pthread -o "$D/small/accept_cli"
  guarded="$D/accept_cli"
fi

# spec: electron/runtime/content/EHJSON.h -- what watches the readers must see a read one byte past a block
status=0
"$guarded" --read-past < /dev/null > "$D/past" 2>&1 || status=$?
if [ "$guarded" = "$D/guarded" ]; then
  # spec: electron/tests/content/accept_cli.c -- it catches the fault, says so and exits with 70, so nothing crashes here
  [ "$status" = 70 ] || bad "Guard Malloc let a read past a block through: status $status"
else
  grep -q heap-buffer-overflow "$D/past" || { bad "AddressSanitizer let a read past a block through: status $status"; cat "$D/past"; }
fi

pids=
run() { # NAME PROGRAM SHARD FILE TestCase...
  name=$1; program=$2; shard=$3; file=$4; shift 4
  ACCEPT_CLI="$program" SMALL_CLI="$D/small/accept_cli" SHARD="$shard" python3 -B "$T/$file" "$@" > "$D/$name.log" 2>&1 &
  pids="$pids $name:$!"
}
run readers "$guarded" 1/1 test_accept_c.py Receipt JSON State
run content "$D/accept_cli" 1/1 test_accept_c.py Content
run reference "$D/accept_cli" 1/1 test_accept_c.py Reference
run receipts "$guarded" 1/1 test_receipt_c.py Reference Parts Disk Launch Limits
run nodes "$guarded" 1/1 test_receipt_c.py Nodes Edits.test_every_id_in_every_world Edits.test_an_entry_withdrawn_or_a_status_worse_is_said_once
for n in 1 2 3 4 5 6 7 8; do
  run "edits-$n" "$D/accept_cli" "$n/8" test_receipt_c.py Edits.test_random
done
for n in 1 2 3 4; do
  run "random-$n" "$D/accept_cli" "$n/4" test_accept_c.py Random
  run "damaged-$n" "$guarded" "$n/4" test_receipt_c.py Damaged
  run "popups-$n" "$D/accept_cli" "$n/4" test_receipt_c.py Popups
done
for p in $pids; do
  if wait "${p#*:}"; then sed "s/^/${p%:*}: /" "$D/${p%:*}.log" | grep -e 'requests of the C' -e 'random [a-z ]*: ' -e ': Ran ' || :
  else bad "${p%:*}"; cat "$D/${p%:*}.log"; fi
done
[ "$fail" = 0 ] || exit 1
echo 'accept-c OK'
