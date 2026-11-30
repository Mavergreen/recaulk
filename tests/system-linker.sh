#!/bin/sh
# platform: macOS-only -- links with 10.9's own /usr/bin/clang and ld64-241, where they are; runs on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "How to use" -- 10.9's linker adds no framework or library a member names unless it force-loads the
#       member, so a program linking librecaulk.a with it names them (the README's flags), or force-loads the archive;
#       without either the same link fails, which is why the README says so
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
flags="-framework CoreFoundation -lobjc -lc++abi"
grep -qF -- "$flags" README.md || { echo "FAIL: README.md \"How to use\" no longer gives 10.9's linker \"$flags\""; exit 1; }
if compiling; then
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
  sysld "$T/lib/librecaulk.a" $flags -o "$(tbin flags)"
  sysld -Wl,-force_load,"$T/lib/librecaulk.a" -o "$(tbin force-load)"
  check_loads "$(tbin flags)" "$(tbin force-load)"
fi
runtime_half
[ -x "$(tbin flags)" ] || { echo "system-linker: not built, as its build host lacked 10.9's linker"; exit 77; }
"$(tbin flags)"
"$(tbin force-load)"
