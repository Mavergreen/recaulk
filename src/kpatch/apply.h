/* spec: docs/kernel-patch-library.md -- kp_apply and kp_restore, once the caller holds the library's lock and knows the
   running kernel; tests/c/kpatch_apply.c runs them on memory of its own */
#ifndef RECAULK_KPATCH_APPLY_H
#define RECAULK_KPATCH_APPLY_H
#include "rules.h"

int kp_apply_locked(const struct kp_plan *plan, const struct kp_kernel *k, struct kp_record **rec, struct kp_result *r);
int kp_restore_locked(struct kp_record *rec, struct kp_result *r);
#endif
