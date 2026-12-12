#!/bin/sh
# platform: host-agnostic -- links x86_64 programs against librecaulk-dlsym.a and librecaulk.a; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: .superpowers/specs/2026-12-09-dlsym-backfills-design.md sections 2 and 5 -- Recaulk's dlsym at run time, opted
#       in by group (static-security, static-system), and not at all (static-none): tests/c/dlsym_backfills.c says
#       which handle each case uses and why it reaches the fallback on 10.9. Its run half runs natively on 10.9 and in
#       the on-mavericks guest (tests/guest/run-runtime-tests.sh); a newer Mac's answers are reasoned, never run there
#       (shipyard conventions, "Rosetta: none").
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
src=tests/c/dlsym_backfills.c
cert=tests/fixtures/trust-root.der
if compiling; then
  DA="$T/lib/librecaulk-dlsym.a"
  D="$(mktemp -d "${TMPDIR:-/tmp}/dlsym-backfills.XXXXXX")"
  trap 'rm -rf "${D:?}"' EXIT
  # platform: tests/c/dlsym_backfills.c header -- the programs export none of their back-fills, so the system's own
  #           lookups miss them on 10.9 and the fallback is what answers
  printf '%s\n' _main _recaulk_dlsym_own __mh_execute_header > "$D/exports"
  # shellcheck disable=SC2086
  cc() {
    _o="$1"; shift
    "$CC" $FLAGS -arch x86_64 -Wall -Werror -Wno-deprecated-declarations -isystem "$T/include/recaulk" "$src" \
      -Wl,-exported_symbols_list,"$D/exports" "$@" -framework Security -framework CoreFoundation $ARCHIVE_LIBS -o "$(tbin "$_o")" \
      || { echo "FAIL: $_o does not link"; exit 1; }
  }
  cc static-security -Wl,-u,___recaulk_dlsym_security "$DA" "$T/lib/librecaulk.a"
  cc static-security-threads -DRECAULK_DLSYM_THREADS -Wl,-u,___recaulk_dlsym_security "$DA" "$T/lib/librecaulk.a"
  cc static-system -Wl,-u,___recaulk_dlsym_system "$DA" "$T/lib/librecaulk.a"
  cc static-none "$T/lib/librecaulk.a"
  check_loads "$(tbin static-security)" "$(tbin static-security-threads)" "$(tbin static-system)" "$(tbin static-none)"
  # spec: 2026-12-09-dlsym-backfills-design.md section 1 (revised) -- each program holds the override and the tables its link named, and no other
  for p in static-security static-security-threads static-system static-none; do
    "$NM" -m "$(tbin "$p")" > "$D/$p.nm"
    case "$p" in static-none) want= ;; static-system) want=___recaulk_dlsym_system ;; *) want=___recaulk_dlsym_security ;; esac
    got="$(awk '$NF ~ /^___recaulk_dlsym_/ && $NF != "___recaulk_dlsym_member" && !/\(undefined\)/ { print $NF }' "$D/$p.nm" | LC_ALL=C sort -u | tr '\n' ' ')"
    [ "$got" = "${want:+$want }" ] || { echo "FAIL: $p holds activators '$got', want '$want'"; exit 1; }
    if [ -n "$want" ]; then
      awk '!/\(undefined\)/ && $NF == "_dlsym"' "$D/$p.nm" | grep -q . || { echo "FAIL: $p does not define dlsym"; exit 1; }
    else
      grep -qF '(undefined) external _dlsym (from libSystem)' "$D/$p.nm" || { echo "FAIL: $p does not import libSystem's dlsym"; exit 1; }
    fi
    # platform: the exports list holds: the back-fills are not exported, or the RTLD_DEFAULT cases prove nothing
    ! "$NM" -gU "$(tbin "$p")" | awk '{ print $NF }' | grep -qx _SecTrustEvaluateWithError \
      || { echo "FAIL: $p exports _SecTrustEvaluateWithError"; exit 1; }
  done
fi
runtime_half
fail=0
# spec: final review of 2026-12-09-dlsym-backfills -- the ok case names each mode must print, so a case that silently stops printing fails
want_security='constructor-first-call
default-handle
dlerror-clear-on-hit
dlerror-kept-on-miss
exact-names
framework-handle
internal-lookups-bypass
never-answered __chk_fail
never-answered posix_spawn_file_actions_addchdir_np
never-answered posix_spawn_file_actions_addfchdir_np
next-self-unchanged
system-wins'
want_threads='concurrent-first-call'
want_system='group-gates default-handle
group-gates framework-handle
never-answered __chk_fail
never-answered posix_spawn_file_actions_addchdir_np
never-answered posix_spawn_file_actions_addfchdir_np
trampoline-no-recursion'
want_none='none-today default-handle
none-today framework-handle'
run() {  # PROGRAM WANT-CASES ARGS...
  _p="$1"; _want="$2"; shift 2
  out="$("$(tbin "$_p")" "$@" 2>&1)" && rc=0 || rc=$?
  printf '%s\n' "$out" | sed "s|^|$_p: |"
  got="$(printf '%s\n' "$out" | sed -n 's/^ok //p' | LC_ALL=C sort)"
  if [ "$got" != "$(printf '%s\n' "$_want" | LC_ALL=C sort)" ]; then
    echo "FAIL: $_p printed the ok cases:"; printf '%s\n' "$got"; echo "want:"; printf '%s\n' "$_want"; fail=1
  fi
  if [ "$rc" != 0 ] || printf '%s\n' "$out" | grep -q '^FAIL' || ! printf '%s\n' "$out" | grep -q '^ok '; then
    echo "FAIL: $_p $* exited $rc"; fail=1
  fi
}
run static-security "$want_security" security "$cert"
run static-security-threads "$want_threads" threads
run static-system "$want_system" system
run static-none "$want_none" none
# spec: 2026-12-09-dlsym-backfills-design.md section 5 -- RTLD_NEXT, RTLD_SELF and a dlopen'ed handle answer as they do without Recaulk
sec="$("$(tbin static-security)" print)" || { echo "FAIL: next-self-unchanged: static-security print failed"; exit 1; }
none="$("$(tbin static-none)" print)" || { echo "FAIL: next-self-unchanged: static-none print failed"; exit 1; }
printf '%s\n' "$sec" | sed 's|^|static-security print: |'
if [ "$sec" = "$none" ] && [ -n "$sec" ]; then
  echo "ok next-self-unchanged (static-security answers as static-none)"
else
  printf '%s\n' "$none" | sed 's|^|static-none print: |'
  echo "FAIL next-self-unchanged: static-security and static-none answer differently"; fail=1
fi
[ "$fail" = 0 ] || exit 1
echo "dlsym-backfills-test OK"
