#!/bin/sh
# platform: host-agnostic -- builds the launcher with clang22 on any host and reads it; runs nothing it builds
# spec: electron/launcher/README.md -- the bytes the interface artifact publishes: the same from any checkout, work
#       directory and environment; x86_64 for 10.9, unsigned, on libSystem alone; and exactly the load commands,
#       undefined symbols and strings reviewed in electron/launcher/*.txt
# spec: electron/launcher/README.md "Tests" -- an override needs no import and no string (main is handed the environment,
#       and a comparison compiles into code), so the proof there is none is a review of the source; launcher.sha256 is
#       the bytes that were reviewed, with the clang22 and the host that built them, and this fails on any others from
#       the same two; another clang22 or host may build others, so there it only says that nobody reviewed them
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/.."
. build/msc.sh
ROOT="$PWD"
S=electron/launcher
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/electron-launcher.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
CL="$(sh build/fetch-clang22.sh)"
PY="$(command -v python3 || echo /usr/bin/python)"

sh build/build-electron-launcher.sh "$D/one"
L="$D/one"

# spec: build/build-electron-launcher.sh -- a second build from another checkout path, work directory and environment
R="$D/another checkout/deeper"
mkdir -p "$R/electron" "$R/components" "$D/other tmp"
cp -R build "$R/build"
cp -R "$S" "$R/electron/launcher"
cp -R components/clang22 "$R/components/clang22"
(
  TMPDIR="$D/other tmp" CPATH=/nonexistent CFLAGS=-DDIALOG_PROGRAM=1 SOURCE_DATE_EPOCH=1 MACOSX_DEPLOYMENT_TARGET=10.12
  CCC_OVERRIDE_OPTIONS='# +-DRECAULK_LAUNCHER_TEST' RECAULK_LAUNCHER_TEST=1 LDFLAGS=-Wl,-no_pie ZERO_AR_DATE=1
  export TMPDIR CPATH CFLAGS SOURCE_DATE_EPOCH MACOSX_DEPLOYMENT_TARGET CCC_OVERRIDE_OPTIONS RECAULK_LAUNCHER_TEST LDFLAGS ZERO_AR_DATE
  cd /
  sh "$R/build/build-electron-launcher.sh" "$D/two"
) || bad "the second build failed"
cmp "$L" "$D/two" || bad "two builds from different places differ"
for p in "$PWD" "$D" "${TMPDIR:-/tmp}" "$CL" .sdk launcher.c; do
  ! grep -qF -- "$p" "$L" || bad "the launcher holds a build path: $p"
done

[ "$("$CL/bin/llvm-lipo" -info "$L" | sed 's/.*: //; s/ *$//')" = x86_64 ] || bad "not a thin x86_64 Mach-O"
"$CL/bin/llvm-otool" -hv "$L" | tail -n 1 | grep -q ' EXECUTE .* PIE$' || bad "not a position-independent executable"
"$CL/bin/llvm-otool" -l "$L" > "$D/load"
exactly() {
  diff -u "$S/$1" "$D/$1" || bad "$2; if the change is meant, review it and record it in $S/$1"
}
# spec: electron/launcher/README.md "Tests" -- as_reviewed SOURCE BINARY: says what is not as reviewed, and nothing when all is
as_reviewed() {
  # spec: electron/launcher/README.md "Finding the runtime" -- no variable or argument has a say in the search: these
  #       lines are all that touch them, main handing them to the entry, the dialog's own, and the one variable refuse()
  #       asks for
  grep -E '(^|[^A-Za-z0-9_])(argc|argv|envp|environ|apple|getenv|asked_to_run_as_node|as_node)([^A-Za-z0-9_]|$)' "$1" | sed 's/^ *//' > "$D/touching"
  diff - "$D/touching" > "$D/touching.diff" <<'EOF' || { echo "other lines than the reviewed ones touch the arguments or the environment:"; cat "$D/touching.diff"; }
typedef int (*electron_main)(int argc, char **argv, char **envp);
char *argv[] = {program, flag, script, NULL}, *envp[] = {path, NULL};
if (posix_spawn(&pid, DIALOG_PROGRAM, &files, &attr, argv, envp) == 0) dialog = pid;
static int asked_to_run_as_node(void) {
const char *value = getenv("ELECTRON_RUN_AS_NODE");
int as_node = asked_to_run_as_node();
write_stderr(line, (size_t)length + 1, as_node ? NODE_SECONDS : STDERR_SECONDS);
ring_after(as_node ? NODE_SECONDS : DIALOG_SECONDS);
if (!as_node) start_dialog();
int main(int argc, char **argv, char **envp) {
return entry(argc, argv, envp);
EOF
  # spec: electron/launcher/README.md "Refusing" -- the timers as the compiler gets them, every macro expanded
  (eval "$(sh "$SHIPYARD_SCRIPTS/cc-env.sh" --sh --arch x86_64 "$ROOT/components/clang22")"
   exec "$CC" --no-default-config --target=x86_64-apple-macos10.9 -isysroot "$SDKROOT" -E -P "$1") > "$D/expanded" || { echo "$1 could not be preprocessed"; return 0; }
  limits="$(sed -n '/ (\*electron_main)(/,$p' "$D/expanded" | tr -s '\n ' ' ' |
    grep -oE '(ring_after|write_stderr|setitimer|alarm|sleep)\([^;{]*;|tv_u?sec = [^;]*;|giving up after " *"[0-9]+"' | tr '\n' ' ')"
  [ "$limits" = "$LIMITS" ] || echo "the time limits are not 300, 5 and 1 seconds: $limits"
}
# spec: electron/launcher/README.md "Tests" -- bytes_as_reviewed BINARY CLANG22 HOST: fails when launcher.sha256 has a line
#       for that clang22 and host and BINARY is not it
bytes_as_reviewed() {
  got="$(sha256 "$1")"
  if grep -q "^$got " "$S/launcher.sha256"; then
    echo "SHA-256 $got: the reviewed bytes"
  elif grep -q " $2 $3\$" "$S/launcher.sha256"; then
    echo "SHA-256 $got is not the reviewed one; review launcher.c and what builds it, then record it in $S/launcher.sha256"
    return 1
  else
    echo "UNREVIEWED: SHA-256 $got, built by clang22 $2 on $3; $S/launcher.sha256 has no line for those"
  fi
}
LIMITS='tv_sec = seconds; tv_sec = 1; tv_usec = timer.it_interval.tv_usec = 0; setitimer(0, &timer, ((void*)0)); ring_after(seconds); giving up after " "300" write_stderr(line, (size_t)length + 1, as_node ? 1 : 5); ring_after(as_node ? 1 : 300); '
sha256() { "$PY" -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$1"; }
said="$(as_reviewed "$S/launcher.c" "$L")"
[ -z "$said" ] || bad "$said"
V="$(cat components/clang22/version)"
bytes_as_reviewed "$L" "$V" "$(uname -s)" || fail=1
awk '$1 == "cmd" { print $2 }' "$D/load" > "$D/load-commands.txt"
exactly load-commands.txt "the load commands are not the reviewed ones"
# spec: electron/launcher/README.md "What it states" -- states BINARY: its minimum and SDK, as the load command has them
states() {
  "$CL/bin/llvm-otool" -l "$1" |
    awk '$1 == "cmd" { v = ($2 ~ /VERSION/) } v && ($1 == "version" || $1 == "sdk" || $1 == "minos") { print $1, $2 }' | xargs
}
STATES='version 10.9 sdk 10.11'
[ "$(states "$L")" = "$STATES" ] || bad "it states $(states "$L"), not $STATES"
for other in 10.9,10.9 10.9,10.12 10.10,10.11; do
  "$PY" - "$L" "$D/other" "$other" <<'EOF'
import struct, sys
data = bytearray(open(sys.argv[1], "rb").read())
at = 32
while struct.unpack_from("<I", data, at)[0] != 0x24:    # LC_VERSION_MIN_MACOSX
    at += struct.unpack_from("<I", data, at + 4)[0]
for i, version in enumerate(sys.argv[3].split(",")):
    major, minor = version.split(".")
    struct.pack_into("<I", data, at + 8 + 4 * i, int(major) << 16 | int(minor) << 8)
open(sys.argv[2], "wb").write(data)
EOF
  [ "$(states "$D/other")" != "$STATES" ] || bad "a launcher that states $other passes"
done
# spec: INGREDIENTS.md "Conformance deviations" sdk-pin -- the compat guard passes it by its declared name alone
guard() {
  mkdir -p "$D/guarded"
  cp "$L" "$D/guarded/$1"
  LIPO="$CL/bin/llvm-lipo" OTOOL="$CL/bin/llvm-otool" NM="$CL/bin/llvm-nm" STRINGS="$CL/bin/llvm-strings" MAVERICKS_ALLOW_ARCHS=x86_64 \
    MAVERICKS_DEVIATIONS_ROOT="$ROOT" sh "$SHIPYARD_SCRIPTS/assert_binary_compatible.sh" "$D/guarded/$1" > "$D/guard" 2>&1
}
guard electron-launcher || bad "the compat guard refuses it: $(cat "$D/guard")"
grep -q 'excused from sdk-pin: states SDK 10.11' "$D/guard" || bad "the compat guard doesn't name the deviation: $(cat "$D/guard")"
! guard another-program || bad "the deviation covers more than the launcher"
grep -q 'sdk' "$D/guard" || bad "the compat guard refuses another name for another reason: $(cat "$D/guard")"
[ "$(awk '$1 == "cmd" { d = ($2 ~ /DYLIB/) } d && $1 == "name" { print $2 }' "$D/load")" = /usr/lib/libSystem.B.dylib ] ||
  bad "it links more than libSystem"
"$CL/bin/llvm-nm" -u --just-symbol-name "$L" | sort > "$D/undefined-symbols.txt"
exactly undefined-symbols.txt "the undefined symbols are not the reviewed ones"
[ "$("$CL/bin/llvm-nm" --defined-only --just-symbol-name "$L" | sort | xargs)" = '__mh_execute_header _main' ] ||
  bad "it exports more than main"

# spec: electron/launcher/README.md "Signing" -- 16 bytes is LC_CODE_SIGNATURE's size
used="$("$CL/bin/llvm-otool" -h "$L" | tail -n 1 | awk '{ print 32 + $7 }')"
text="$(awk '$1 == "sectname" { t = ($2 == "__text") } t && $1 == "offset" { print $2 }' "$D/load")"
[ $((text - used)) -ge 1024 ] || bad "only $((text - used)) bytes for a signer's load command"

# spec: electron/launcher/README.md "Tests" -- the test build's settings are in the test build and not in this one
"$PY" electron/tests/launcher/read_strings.py "$L" | sort > "$D/strings.txt" || bad "its strings could not be read"
sort "$S/strings.txt" > "$D/want-strings"
diff -u "$D/want-strings" "$D/strings.txt" || bad "the strings are not the reviewed ones; if the change is meant, review it and record it in $S/strings.txt"
sh build/build-electron-launcher.sh --test-variant "$D/test"
"$PY" electron/tests/launcher/read_strings.py "$D/test" | sort > "$D/test-strings"
sed -e 's,^/usr/bin/osascript$,./dialog,' -e 's,^/usr/local/.*/runtime\.dylib$,./installed/runtime.dylib,' \
  -e 's/ giving up after 300$/ giving up after 3/' "$S/strings.txt" | sort | diff - "$D/test-strings" ||
  bad "the test build's strings differ from the published ones in more than its two paths and its limit"
[ "$(grep -c RECAULK_LAUNCHER_TEST "$S/launcher.c")" = 2 ] && [ "$(grep -c '^#if' "$S/launcher.c")" = 1 ] ||
  bad "launcher.c has another conditional than the one block of settings"

# spec: electron/launcher/README.md "Tests" -- it must be able to fail: a launcher that takes its runtime from a variable
#       and waits a hundred times as long has the reviewed load commands, undefined symbols and, but for the
#       dialog's limit, strings
"$PY" - "$S/launcher.c" "$R/electron/launcher/launcher.c" <<'EOF'
import sys
s = open(sys.argv[1]).read()
for old, new in (("DIALOG_SECONDS 300\n", "DIALOG_SECONDS 30000\n"), ("STDERR_SECONDS 5\n", "STDERR_SECONDS 500\n"),
                 ("    if (found != FOUND) refuse();\n",
                  "    for (; *envp; envp++)\n"
                  "        if ((*envp)[0] == 'R' && (*envp)[1] == 'X' && (*envp)[2] == '=') found = find_entry(*envp + 3, &entry);\n"
                  "    if (found != FOUND) refuse();\n")):
    if s.count(old) != 1:
        sys.exit("the mutant has no place for %r" % old)
    s = s.replace(old, new)
open(sys.argv[2], "w").write(s)
EOF
sh "$R/build/build-electron-launcher.sh" "$D/mutant"
as_reviewed "$R/electron/launcher/launcher.c" "$D/mutant" > "$D/mutant.said"
read -r _ reviewed_with reviewed_on < "$S/launcher.sha256"
! bytes_as_reviewed "$D/mutant" "$reviewed_with" "$reviewed_on" > /dev/null || bad "other bytes from the reviewed clang22 and host pass"
case "$(bytes_as_reviewed "$D/mutant" 0.0.0 "$reviewed_on")" in UNREVIEWED:*) ;; *) bad "another clang22's bytes are not called unreviewed" ;; esac
case "$(bytes_as_reviewed "$D/mutant" "$reviewed_with" Other)" in UNREVIEWED:*) ;; *) bad "another host's bytes are not called unreviewed" ;; esac
for want in 'touch the arguments or the environment' 'time limits are not 300, 5 and 1'; do
  grep -q "$want" "$D/mutant.said" || bad "a launcher with an override and wrong limits passes: nothing says '$want'"
done

[ "$fail" = 0 ] && echo "electron-launcher OK"
exit "$fail"
