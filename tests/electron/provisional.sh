#!/bin/sh
# platform: host-agnostic -- python3, grep and the host's own C compiler
# spec: electron/runtime-support/provisional/receipt-schema.json, observation-schema.json, requirements.json -- what is
#       proposed to Drydock for the receipt, the observations and the WebKit floor. PROVISIONAL until Drydock agrees, so
#       passing is no conformance
set -eu
cd "$(dirname "$0")/../.."
P=electron/runtime-support/provisional
S=electron/runtime-support/webkit-order
D="$(mktemp -d "${TMPDIR:-/tmp}/provisional.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 to run the provisional schemas' tests"; exit 1; }
python3 -B -m unittest electron/tests/provisional/test_schemalib.py electron/tests/provisional/test_provisional.py

# platform: the program runs here, so it is the host's: neither the caller's CC nor its SDK, which may be 10.9's
env -u SDKROOT cc -std=c99 -pedantic -Wall -Wextra -Werror -I"$S" "$S/compare.c" "$S/webkit_order.c" -o "$D/compare"
floor="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["webkit"]["floor"])' "$P/requirements.json")"
said="$(printf '%s\t%s\n' "$floor" "$floor" 9625.2.8.11.9.1 "$floor" 9625.2.8.11.10 "$floor" 9625 "$floor" | "$D/compare" | tr '\n' ' ')"
[ "$said" = 'same older newer unknown ' ] || { echo "FAIL: recaulk_webkit_order says of the floor $floor: $said"; exit 1; }

# spec: 2026-12-25 task 4B -- the names in EHReceipt.c are compared with the schema's when that file is merged
[ ! -e electron/runtime/content/EHReceipt.c ] ||
  { echo "FAIL: EHReceipt.c is here: compare the field names in its table with $P/receipt-schema.json's, in this test"; exit 1; }
echo 'electron/provisional OK (PROVISIONAL: Drydock has not agreed these schemas)'
