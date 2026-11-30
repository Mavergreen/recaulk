#!/bin/sh
# platform: macOS-only -- links with 10.9's own /usr/bin/clang and ld64-241 and runs the result, all on a 10.9 box with the
#           Command Line Tools; not a guest runtime test, since a build host without ld64-241 cannot build its half
# spec: README.md "How to use" -- 10.9's linker adds no framework or library a member names unless it force-loads the
#       member, so a program linking librecaulk.a with it names them (the README's flags), or force-loads the archive;
#       without either the same link fails, which is why the README says so
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
flags="-framework CoreFoundation -lobjc -lc++abi"
grep -qF -- "$flags" README.md || { echo "FAIL: README.md \"How to use\" no longer gives 10.9's linker \"$flags\""; exit 1; }
compiling || { echo "system-linker: links and runs in one place, which this run phase is not"; exit 77; }
# platform: only 10.9's Command Line Tools ship ld64-241; a newer Mac's linker is another one
/usr/bin/ld -v 2>&1 | grep -q 'PROJECT:ld64-241\.' \
  || { echo "system-linker: needs 10.9's /usr/bin/clang and ld64-241, which this host lacks"; exit 77; }
# platform: 10.9's env(1) has no -u, so the subshell drops SDKROOT: the link is a 10.9 user's, with the system's headers
sysld() { (unset SDKROOT; /usr/bin/clang -arch x86_64 -mmacosx-version-min=10.9 -Wall -Werror -isystem "$T/include/recaulk" \
  tests/c/system_linker.c "$@"); }
D="$(mktemp -d "${TMPDIR:-/tmp}/system-linker.XXXXXX")"
trap 'rm -rf "$D"' EXIT
if sysld "$T/lib/librecaulk.a" -o "$D/bare" > "$D/bare.log" 2>&1; then
  echo "FAIL: control: 10.9's linker linked librecaulk.a without the flags, so README.md's are no longer needed"; exit 1
fi
# shellcheck disable=SC2086
sysld "$T/lib/librecaulk.a" $flags -o "$D/flags"
sysld -Wl,-force_load,"$T/lib/librecaulk.a" -o "$D/force-load"
check_loads "$D/flags" "$D/force-load"
"$D/flags"
"$D/force-load"
echo "system-linker: ok"
