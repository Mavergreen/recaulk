#!/bin/sh
# platform: host-agnostic -- runs tests/inputs-cover-build.sh on a copy of the checkout with no build; it builds nothing
# spec: tests/inputs-cover-build.sh -- a static check that fails is a FAIL even where no build is there to SKIP on: a
#       keyed test declaring "# inputs:" without $RECAULK_PASS_CLEAN/test.sh, in a checkout with no build, exits 1
#       and says why, not 77
set -eu
cd "$(dirname "$0")/.."
d="$(mktemp -d "${TMPDIR:-/tmp}/inputs-cover-build-fail-first.XXXXXX")"
trap 'rm -rf "${d:?}"' EXIT
mkdir -p "$d/repo/tests" "$d/nobuild"
cp -R build "$d/repo/build"
cp tests/inputs-cover-build.sh tests/makefile-inputs.sh tests/sdk-metadata-compile.sh "$d/repo/tests/"
printf '%s\n' '#!/bin/sh' '# platform: host-agnostic' '# inputs: tests/unclean.sh' 'exit 0' > "$d/repo/tests/unclean.sh"
rc=0
( unset MAVERICKS_ROOT; RECAULK_BUILD="$d/nobuild"; export RECAULK_BUILD
  sh "$d/repo/tests/inputs-cover-build.sh" ) > "$d/log" 2>&1 || rc=$?
fail=0
[ "$rc" -eq 1 ] || { echo "FAIL: inputs-cover-build.sh exited $rc, not 1, on a failed static check with no build: $(cat "$d/log")"; fail=1; }
grep -q 'unclean.sh declares "# inputs:" without' "$d/log" \
  || { echo "FAIL: inputs-cover-build.sh did not say which check failed: $(cat "$d/log")"; fail=1; }
[ "$fail" = 0 ] && echo "PASS: inputs-cover-build-fail-first"
exit "$fail"
