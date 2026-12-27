/* spec: docs/kernel-patch-library.md -- the library's pure parts: no kernel calls, so tests/kpatch-rules-test.sh builds
   them into a program */
#ifndef RECAULK_KPATCH_RULES_H
#define RECAULK_KPATCH_RULES_H
#include "../kext/core.h"

/* every one of names[0..n) is a name: not NULL, not empty */
int kp_names_ok(const char *const *names, size_t n);

/* __DATA,__data's address and size, as an in-memory 64-bit Mach header gives them; ESRCH when it names none, or a
   command or section count runs past what holds it */
int kp_live_data(const void *mh, uint64_t *addr, uint64_t *size);

/* Turns the resolver's answer (err and rwhy) for want[0..n) into kp_resolve's: live[] all filled or all 0, and why.
   Every want[i].found must have been 0 before the resolver ran. */
int kp_resolve_result(int err, const char *rwhy, const struct rk_sym *want, size_t n, uint64_t slide, uint64_t *live,
    char *why, size_t whylen);
#endif
