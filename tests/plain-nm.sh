#!/bin/sh
# platform: host-agnostic
# platform: /usr/bin/nm and llvm-nm 22 -A -m names.a gave identical listings for
#           this Apple clang 6 object (cmp exited 0). Include a path with spaces.
set -eu
cd "$(dirname "$0")/.."
f=tests/fixtures/plain-nm/names.txt
provider() { awk -v s="$1" -f tests/helpers/text-provider.awk; }
for symbol in _coalesced _ordinary; do
  got="$(sed 's|^|a path/|' "$f" | provider "$symbol")"
  [ "$got" = names.o ] || { echo "FAIL: $symbol came from $got"; exit 1; }
  if cat "$f" "$f" | provider "$symbol"; then echo "FAIL: duplicate $symbol"; exit 1; fi
done
for symbol in _local _table _pending _coalesced.eh; do
  if provider "$symbol" < "$f"; then echo "FAIL: accepted $symbol"; exit 1; fi
done
echo 'plain nm OK'
