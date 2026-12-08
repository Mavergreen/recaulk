#!/bin/sh
# platform: host-agnostic -- builds a Foundation and AppKit program with clang22 against the pinned 10.9 SDK; runs it on 10.9 (RECAULK_TEST_PHASE)
# spec: sdk-metadata/objc-implemented-by-10.9.txt -- every entry's class has the method on 10.9 itself, without
#       librecaulk-objc.a, so the gate may leave it ungated (tests/objc-provider-audit.sh reads the list's other rules)
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
IMPL=sdk-metadata/objc-implemented-by-10.9.txt
# spec: sdk-metadata/objc-implemented-by-10.9.txt -- its entries as CLASS KIND SELECTOR words
entries() { grep -v '^#' "$1" | awk -F '\t' 'NF { print $1, $2, $3 }'; }
if compiling; then
  # platform: Foundation and AppKit only, never librecaulk-objc.a, so a Recaulk provider cannot make an entry pass
  "$CC" $FLAGS -Wall -Werror tests/c/objc_implemented_by_109.c -framework Foundation -framework AppKit -lobjc \
    -o "$(tbin implemented)"
  check_loads "$(tbin implemented)"
fi
runtime_half
[ -n "$(entries "$IMPL")" ] || { echo "FAIL: $IMPL lists nothing"; exit 1; }
# platform: the check sees the process's classes, so a method injected into it (a MIP bundle, say) would pass as
#   10.9's own; the CI guest loads none
# shellcheck disable=SC2046
out="$("$(tbin implemented)" $(entries "$IMPL"))" \
  || { echo "FAIL: 10.9 lacks a method $IMPL lists:"; echo "$out"; exit 1; }
# platform: the negative control -- a selector 10.9 lacks is named, so the check above can fail
for k in - +; do
  if out="$("$(tbin implemented)" NSProcessInfo "$k" recaulkAuditProbe)"; then
    echo "FAIL: control: NSProcessInfo $k recaulkAuditProbe was found"; exit 1
  fi
  [ "$out" = "missing: NSProcessInfo $k recaulkAuditProbe" ] || { echo "FAIL: control said: $out"; exit 1; }
done
echo "objc-implemented-by-109 OK"
