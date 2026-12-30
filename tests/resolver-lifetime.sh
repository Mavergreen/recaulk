#!/bin/sh
# platform: host-agnostic
# spec: docs/kernel-patch-library.md "Resolver lifetime" -- model both compiler epilogues seen in the packages.
set -eu
cd "$(dirname "$0")/.."
check() { LC_ALL=C awk -v worker=_worker -f build/check-resolver.awk; }
good='_worker:
01 callq _resolve
02 callq _lck_mtx_lock
03 callq _thread_wakeup_prim
04 popq %rbp
05 jmp _lck_mtx_unlock
06 nopl (%rax)'
printf '%s\n' "$good" | check
reject() {
  if check >/dev/null; then echo "FAIL: accepted $1"; exit 1; fi
}
printf '%s\n' "$good" | sed 's/jmp /callq /' | reject 'return into extension'
printf '%s\n' "$good" | sed '/wakeup/d' | reject 'missing wakeup'
printf '%s\n' "$good" | sed '/unlock/d' | reject 'missing unlock'
printf '%s\n' "$good" | sed 's/popq/jne/' | reject 'branch'
printf '%s\n' "$good" | sed 's/worker/other/' | reject 'missing worker'
printf '%s\n' "$good" "$good" | reject 'duplicate worker'
printf '%s\n' "$good" '07 retq' | reject 'trailing return'
echo "resolver-lifetime OK"
