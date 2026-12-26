#!/bin/sh
# platform: macOS-only -- copies the built tree, then compiles, links and runs against the copy in one place, with 10.9's
#           /usr/bin/clang and ld64-241 where present, else the release's clang22; not a guest runtime test, since the
#           rpath recaulk-config prints names the copy, which exists only on the host that made it
# spec: README.md "How to use" -- bin/recaulk-config, reached through a symlink, prints the flags of the tree it sits
#       in, wherever that is unpacked (here a path holding spaces); a program compiles and links with them and runs,
#       the --dylib-libs one with no DYLD_LIBRARY_PATH, loading the copy's dylib; the same dylib link with no rpath does
#       not load, which is why --dylib-libs carries one
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
fail() { echo "FAIL: $*"; exit 1; }
compiling || { echo "recaulk-config: copies, links and runs in one place, which this run phase is not"; exit 77; }
[ -f "$T/bin/recaulk-config" ] || fail "the built tree $T has no bin/recaulk-config"
D="$(mktemp -d "${TMPDIR:-/tmp}/recaulk-config.XXXXXX")"
D="$(cd "$D" && pwd -P)"
trap 'rm -rf "${D:?}"' EXIT
mkdir -p "$D/un,packed copy" "$D/link bin" "$D/other bin"
cp -R "$T" "$D/un,packed copy/recaulk"
P="$(cd "$D/un,packed copy/recaulk" && pwd -P)"
# spec: README.md "How to use" -- the mavergreen helper links a product's bin/ entries into /usr/local/mavergreen/bin:
#       an absolute link, a relative one, and a link to a link all lead back to the copy
ln -s "$P/bin/recaulk-config" "$D/link bin/recaulk-config"
ln -s "../un,packed copy/recaulk/bin/recaulk-config" "$D/link bin/relative"
ln -s "../link bin/relative" "$D/other bin/chained"
# platform: a relative link read through a directory that is itself a link (a bin/ kept on another volume, or in a
#           link farm) climbs from where that directory really is, which a textual bin/.. would not find
mkdir -p "$D/farm/real bin"
ln -s "../../un,packed copy/recaulk/bin/recaulk-config" "$D/farm/real bin/recaulk-config"
ln -s "farm/real bin" "$D/linked dir"
L="$D/link bin/recaulk-config"

for via in "$L" "$D/link bin/relative" "$D/other bin/chained" "$D/linked dir/recaulk-config"; do
  got="$("$via" --prefix)" || fail "$via --prefix exited non-zero"
  [ "$got" = "$P" ] || fail "$via --prefix printed '$got', not the copy's '$P'"
done
got="$(PATH="$D/link bin:$PATH" recaulk-config --prefix)" || fail "recaulk-config --prefix, found on PATH, exited non-zero"
[ "$got" = "$P" ] || fail "recaulk-config found on PATH printed '$got', not '$P'"
got="$(cd "$P/bin" && sh recaulk-config --prefix)" || fail "sh recaulk-config --prefix from bin/ exited non-zero"
[ "$got" = "$P" ] || fail "sh recaulk-config from bin/ printed '$got', not '$P'"

cflags="$("$L" --cflags)"; libs="$("$L" --libs)"; dylibs="$("$L" --dylib-libs)"
# spec: README.md "How to use" -- a path holding a space is single-quoted, so the flags are shell words for eval; the
#       rpath goes to the linker through -Xlinker, since -Wl, would split a path at its comma
[ "$cflags" = "-isystem '$P/include/recaulk'" ] || fail "--cflags printed '$cflags'"
[ "$libs" = "'$P/lib/librecaulk.a' -framework CoreFoundation -lobjc -lc++abi" ] || fail "--libs printed '$libs'"
[ "$dylibs" = "'-L$P/lib' -lRecaulkSystem -Xlinker -rpath -Xlinker '$P/lib'" ] || fail "--dylib-libs printed '$dylibs'"

v="$("$L" --version)" || fail "--version exited non-zero"
[ -n "$v" ] && [ "$v" = "$(cat "$P/share/recaulk/version")" ] \
  || fail "--version printed '$v', not share/recaulk/version's '$(cat "$P/share/recaulk/version" 2>/dev/null)'"
# spec: README.md "How to use" -- share/recaulk/version holds one line, the version; a file that is empty or holds
#       more than one line is not one this tree's build wrote, and --version says so rather than print it
cp "$P/share/recaulk/version" "$D/version.kept"
for bad_v in '' 'two
lines'; do
  printf '%s' "$bad_v" > "$P/share/recaulk/version"
  rc=0; "$L" --version > "$D/v.out" 2> "$D/v.err" || rc=$?
  [ "$rc" = 1 ] && [ ! -s "$D/v.out" ] && grep -q 'is not one line' "$D/v.err" \
    || fail "--version with a version file of '$bad_v' exited $rc and printed '$(cat "$D/v.out" "$D/v.err")'"
done
printf 'no-newline' > "$P/share/recaulk/version"
[ "$("$L" --version)" = no-newline ] || fail "--version of a one-line file with no newline printed '$("$L" --version)'"
cp "$D/version.kept" "$P/share/recaulk/version"
for args in "" --bogus "--prefix --cflags"; do
  rc=0
  # shellcheck disable=SC2086
  "$L" $args > "$D/usage.out" 2> "$D/usage.err" || rc=$?
  [ "$rc" = 2 ] || fail "recaulk-config '$args' exited $rc, not 2"
  [ ! -s "$D/usage.out" ] && grep -q '^usage: ' "$D/usage.err" \
    || fail "recaulk-config '$args' printed no usage on stderr alone: $(cat "$D/usage.out" "$D/usage.err")"
done

# platform: only 10.9's Command Line Tools ship ld64-241, which needs --libs' frameworks and libraries named; elsewhere
#           the release's clang22 and SDK, as built.sh gives them
if /usr/bin/ld -v 2>&1 | grep -q 'PROJECT:ld64-241\.'; then
  build() { (unset SDKROOT; /usr/bin/clang -arch x86_64 -mmacosx-version-min=10.9 -Wall -Werror "$@"); }
else
  # shellcheck disable=SC2086
  build() { "$CC" $FLAGS -arch x86_64 -Wall -Werror "$@"; }
fi
# platform: one back-fill, clock_gettime and its CLOCK_MONOTONIC, which 10.9's headers and libSystem lack
cat > "$D/prog.c" <<'EOF'
#include <stdio.h>
#include <time.h>
int main(void) {
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) { puts("clock_gettime failed"); return 1; }
  puts("recaulk-config: ran");
  return 0;
}
EOF
eval "build $cflags \"\$D/prog.c\" $libs -o \"\$D/static\""
eval "build $cflags \"\$D/prog.c\" $dylibs -o \"\$D/dynamic\""
build -isystem "$P/include/recaulk" "$D/prog.c" -L"$P/lib" -lRecaulkSystem -o "$D/no-rpath"
check_loads "$D/static" "$D/dynamic" "$D/no-rpath"
"${OTOOL:-otool}" -L "$D/dynamic" | grep -q '^[[:space:]]*@rpath/libRecaulkSystem\.dylib ' \
  || fail "the --dylib-libs program does not load @rpath/libRecaulkSystem.dylib: $("${OTOOL:-otool}" -L "$D/dynamic" | tr '\n' ' ')"

# platform: with no DYLD_* variable, only the program's own load commands and rpaths find a library
nodyld() { (unset DYLD_LIBRARY_PATH DYLD_FALLBACK_LIBRARY_PATH DYLD_INSERT_LIBRARIES DYLD_PRINT_LIBRARIES; "$@"); }
out="$(nodyld "$D/static")" || fail "the --libs program exited non-zero: $out"
[ "$out" = "recaulk-config: ran" ] || fail "the --libs program printed '$out'"
out="$(nodyld env DYLD_PRINT_LIBRARIES=1 "$D/dynamic" 2>&1)" || fail "the --dylib-libs program exited non-zero: $out"
printf '%s\n' "$out" | grep -qx 'recaulk-config: ran' || fail "the --dylib-libs program printed '$out'"
printf '%s\n' "$out" | grep -qF "$P/lib/libRecaulkSystem.dylib" \
  || fail "the --dylib-libs program did not load the copy's $P/lib/libRecaulkSystem.dylib: $out"
# spec: tests/no-crash-reports.sh -- dyld refuses a launch with a trap, which leaves a crash report
if [ -x /usr/local/sbin/guest-macosx-shutdown ]; then
  if out="$(nodyld "$D/no-rpath" 2>&1)"; then
    fail "control: a program linked -lRecaulkSystem with no rpath ran, so --dylib-libs' rpath is not what finds the dylib"
  fi
  printf '%s\n' "$out" | grep -qF '@rpath/libRecaulkSystem.dylib' \
    || fail "control: the program with no rpath failed, but not for want of @rpath/libRecaulkSystem.dylib: $out"
else echo "SKIP the control with no rpath: dyld's refusal leaves a crash report, so it runs only in the disposable guest"; fi
echo "recaulk-config OK"
