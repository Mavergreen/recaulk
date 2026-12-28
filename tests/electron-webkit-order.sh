#!/bin/sh
# platform: host-agnostic -- the host's own C compiler, and python 3 or 10.9's python 2.7
# spec: electron/runtime-support/webkit-order/webkit_order.h -- the order of WebKit versions the loader and Drydock
#       share: hand-written cases, then the function against electron/content/webkit-order.json
set -eu
cd "$(dirname "$0")/.."
S=electron/runtime-support/webkit-order
J=electron/content/webkit-order.json
D="$(mktemp -d "${TMPDIR:-/tmp}/webkit-order.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
fail=0
bad() { echo "FAIL: $*"; fail=1; }

# platform: the programs run here, so they are the host's: neither the caller's CC nor its SDK, which may be 10.9's
for u in unit compare; do
  (unset SDKROOT; exec cc -std=c99 -pedantic -Wall -Wextra -Werror -I"$S" "$S/$u.c" "$S/webkit_order.c" -o "$D/$u") || exit 1
done
"$D/unit" || fail=1
PY="$(command -v python3 || echo /usr/bin/python)"
"$PY" "$S/check-data.py" "$J" "$D/compare" || fail=1

# spec: electron/content/schemas/receipt-schema.json, rule webkit -- the floor is one that the function can order
floor="$("$PY" -c 'import json, sys; print(json.load(open(sys.argv[1]))["webkit"]["floor"])' electron/content/I1-C0/requirements.json)"
said="$(printf '%s\t%s\n' "$floor" "$floor" 9625.2.8.11.9.1 "$floor" 9625.2.8.11.10 "$floor" 9625 "$floor" | "$D/compare" | tr '\n' ' ')"
[ "$said" = 'same older newer unknown ' ] || bad "recaulk_webkit_order says of the floor $floor: $said"

# spec: electron/runtime-support/webkit-order/check-data.py -- it must be able to fail: two versions swapped, a known
#       version called unknown, and an unknown one listed in the order
spoil() {
  "$PY" - "$J" "$D/spoiled.json" "$1" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1]))
v, u = d["versions"], d["unknown"]
if sys.argv[3] == "swapped": v[0], v[1] = v[1], v[0]
elif sys.argv[3] == "known-as-unknown": u.append({"version": v[0]["version"] + ".1", "why": "x"})
elif sys.argv[3] == "loose": d["order"]["form"] = d["order"]["form"].strip("^$")
else: v.append({"version": u[1]["version"], "what": "x", "evidence": "x"})
json.dump(d, open(sys.argv[2], "w"))
EOF
  "$PY" "$S/check-data.py" "$D/spoiled.json" "$D/compare" > "$D/said" 2>&1 || :
  grep -q "^FAIL: $2" "$D/said" || bad "check-data.py does not say what is wrong with data with a version $1: $(head -n 3 "$D/said")"
}
spoil swapped 'the data.s rule calls'
spoil known-as-unknown '.* is listed as unknown'
spoil loose 'the data.s form does not say'
spoil unknown-as-known 'the data.s rule calls'
[ "$fail" = 0 ] && echo "electron-webkit-order OK"
exit "$fail"
