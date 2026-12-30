# spec: docs/kernel-patch-library.md "Resolver lifetime" -- llvm-otool -tvV on the linked bundle.
$0 == worker ":" { active = 1; found++; next }
/^[^[:space:]]+:$/ { active = 0 }
!active { next }
$1 !~ /^[0-9a-fA-F]+$/ { bad = 1; next }
$3 == "_lck_mtx_lock" && $2 == "callq" && phase == 0 { phase = 1; next }
$3 == "_thread_wakeup_prim" && $2 == "callq" && phase == 1 { phase = 2; next }
$3 == "_lck_mtx_unlock" {
    if (phase != 2 || $2 !~ /^jmpq?$/) bad = 1
    phase = 3
    next
}
phase == 3 && $2 !~ /^nop/ { bad = 1 }
$2 ~ /^(ret|j|loop)/ || (phase && $2 ~ /^call/) { bad = 1 }
END {
    if (found != 1 || phase != 3 || bad) {
        print "FAIL: " worker " must wake the waiter and leave extension code before unlocking"
        exit 1
    }
}
