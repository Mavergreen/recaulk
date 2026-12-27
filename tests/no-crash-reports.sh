#!/bin/sh
# platform: host-agnostic -- reads the tests as text
# platform: 10.9 writes a crash report, and may show a dialog, for each program that one of these signals ends, so no test may
#       leave one on somebody's Mac. A stand-in exits 128 + N where a shell waits for it, or ends by KILL, which leaves none; a program
#       of a test's own handles the signal; and what must really crash runs only where guest-macosx-shutdown is, in the
#       disposable guest. This finds the shell, Python and JavaScript that send one, and holds that each program made from the
#       Electron host's sources catches its own faults and exceptions. It can not see another compiled program that crashes, or
#       dyld refusing a launch, which is a trap too.
set -eu
cd "$(dirname "$0")/.."
signals='(SIG)?(SEGV|ABRT|BUS|ILL|TRAP|FPE|SYS|QUIT)'
end='([^A-Za-z0-9]|$)'
sends="kill +(-s +)?-?($signals|[4568]|1[012])$end|kill +-\"?[\$]\(\(|(kill[a-z]*|raise(_signal)?)\((.*[^A-Za-z])?$signals$end|(os|process)\.abort\("
# spec: tests/no-crash-reports.sh -- the controls, in two parts so that this file is not found: each is seen, and what sends another signal is not
for sent in '-SEGV $$' '-s ABRT 7' '-11 $$' '-$((status - 128)) $$' '(os.getpid(), signal.SIGBUS)'; do
  printf 'kill %s\n' "$sent" | sed 's/kill (/kill(/' | grep -qE "$sends" || { echo "FAIL: the control 'kill $sent' is not seen"; exit 1; }
done
for sent in '-KILL $$' '-0 "$pid"' '-9 "$pid"' '-15 7' '-TERM $PPID' '-"$1" 7' '(os.getpid(), signal.SIGKILL)'; do
  ! printf 'kill %s\n' "$sent" | sed 's/kill (/kill(/' | grep -qE "$sends" || { echo "FAIL: the control 'kill $sent' is taken for a crash"; exit 1; }
done
found="$(find tests electron/tests -type f \( -name '*.sh' -o -name '*.py' -o -name '*.js' \) ! -path tests/no-crash-reports.sh \
  -exec grep -nE "$sends" /dev/null {} + || :)"
[ -z "$found" ] || { echo "FAIL: these leave a crash report on a Mac:"; printf '%s\n' "$found"; exit 1; }
# spec: electron/tests/unit/faults.h -- first in main; or a program whose output is read by another catches them in its own way
catches() {
  awk '/^int main\(/ { inside = 1; next } inside { caught = ($0 ~ /^ *leaveNoCrashReport\(\);/); exit } END { exit !caught }' "$1" && return 0
  grep -qE '\{[^}]*SIGSEGV[^}]*SIGABRT[^}]*\}' "$1" && grep -q 'NSSetUncaughtExceptionHandler(' "$1"
}
tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
printf 'int main(void) {\n    alarm(1);\n    leaveNoCrashReport();\n' > "$tmp"
! catches "$tmp" || { echo 'FAIL: the control that catches its faults too late is not seen'; exit 1; }
printf 'int main(void) { return 0; }\n' > "$tmp"
! catches "$tmp" || { echo 'FAIL: a one-line main without a fault handler was accepted'; exit 1; }
printf 'int main(void) {\n    leaveNoCrashReport();\n    alarm(1);\n' > "$tmp"
catches "$tmp" || { echo 'FAIL: the control that catches its faults is not known'; exit 1; }
programs="$(find electron/tests/unit electron/tests/loader -type f -name '*.m' -exec grep -lE '(^|[^A-Za-z_])main\(' {} +)"
[ -n "$programs" ] || { echo 'FAIL: no Objective-C program was found'; exit 1; }
for program in $programs; do
  catches "$program" || { echo "FAIL: $program can leave a crash report: its main does not begin with leaveNoCrashReport()"; exit 1; }
done
echo 'no-crash-reports OK'
