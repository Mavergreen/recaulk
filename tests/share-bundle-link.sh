#!/bin/sh
# platform: macOS-only -- links with the installed clang22 and its own default configuration, on a Mac that has it; build phase
# spec: README.md "Loadable modules and plugins" -- clang22 (or clang22-cross) as it comes links Recaulk into every
#       image it links, a -bundle with -undefined dynamic_lookup included, so a module built with it carries its own
#       Recaulk copy and leaves no ___recaulk_ name undefined. (The cfg binds the INSTALLED Recaulk, not this build's: the question is
#       what the cfg puts on the link line, not which Recaulk.)
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
compiling || { echo "share-bundle-link: links in one place, which this run phase is not"; exit 77; }
# platform: the Mavericks box has clang22, a macOS runner clang22-cross, as tests/objc-provider-gate.sh probes
if [ -z "${CLANG22:-}" ]; then
  for c in /usr/local/mavergreen/clang22/bin/clang /usr/local/mavergreen/clang22-cross/bin/clang; do
    [ -x "$c" ] && CLANG22=$c && break
  done
fi
[ -n "${CLANG22:-}" ] && [ -x "$CLANG22" ] || { echo "share-bundle-link: needs the installed clang22 or clang22-cross, which this host lacks"; exit 77; }
D="$(mktemp -d "${TMPDIR:-/tmp}/share-bundle-link.XXXXXX")"
trap 'rm -rf "$D"' EXIT
cat > "$D/m.c" <<'C'
#include <math.h>
double module_fma(double a, double b, double c) { return fma(a, b, c); }
C
# spec: README.md "Loadable modules and plugins" -- the plain -bundle is what Python's builds link; the -undefined dynamic_lookup one is the same with the host's names left open
# platform: clang22's llvm-nm (built.sh's recaulk_tools), never the command-line tools' nm, which the 10.9 guest tier lacks
for mode in "-bundle -undefined dynamic_lookup" "-bundle"; do
  # shellcheck disable=SC2086
  "$CLANG22" $mode "$D/m.c" -o "$D/m.so"
  if "$NM" -u "$D/m.so" | grep -q '___recaulk_'; then
    echo "FAIL: clang22's default cfg left a Recaulk name undefined in '$mode':"; "$NM" -u "$D/m.so" | grep '___recaulk_'; exit 1
  fi
  "$NM" "$D/m.so" | grep -q ' [Tt] ___recaulk_fma$' || { echo "FAIL: '$mode' does not define ___recaulk_fma"; exit 1; }
done
echo "share-bundle-link OK ($CLANG22)"
