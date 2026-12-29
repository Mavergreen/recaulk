/* spec: docs/kernel-patch-library.md -- the library's pure parts: no kernel calls, so tests/kpatch-rules-test.sh builds
   them into a program */
#ifndef RECAULK_KPATCH_RULES_H
#define RECAULK_KPATCH_RULES_H
#include "../kext/core.h"
#include "kpatch.h"

/* every one of names[0..n) is a name: not NULL, not empty */
int kp_names_ok(const char *const *names, size_t n);

/* __DATA,__data's address and size, as an in-memory 64-bit Mach header gives them; ESRCH when it names none, or a
   command or section count runs past what holds it */
int kp_live_data(const void *mh, uint64_t *addr, uint64_t *size);

/* Turns the resolver's answer (err and rwhy) for want[0..n) into kp_resolve's: live[] all filled or all 0, and why.
   Every want[i].found must have been 0 before the resolver ran. */
int kp_resolve_result(int err, const char *rwhy, const struct rk_sym *want, size_t n, uint64_t slide, uint64_t *live,
    char *why, size_t whylen);

/* 0; or EINVAL with r->state KP_REFUSED, r->site the first bad site (KP_NO_SITE for the plan itself) and r->why. It reads
   only the plan, never the kernel. */
int kp_plan_check(const struct kp_plan *p, const struct kp_kernel *k, struct kp_result *r);

/* ---- records: every applied plan, copied whole, since its kext's memory can go away. The caller holds the lock. ---- */
#define KP_MAX_RECORDS 32
struct kp_rsite {
	uint32_t kind, span, flags, len, write_off, write_len;
	uint64_t addr, original;
	uint32_t stub;						/* a hook's */
	kp_handler_t handler;
	uint8_t expect[KP_MAX_LEN], replace[KP_MAX_LEN];	/* replace: a hook's are filled in by apply.c */
	char name[KP_MAX_NAME];
};
struct kp_record {
	uint64_t id;		/* never 0, never used again: the kext's handle */
	uint32_t used, leave, nsites;
	uint32_t draining;	/* the kernel's bytes are back, but a thread may still be in a handler */
	char owner[KP_MAX_OWNER], name[KP_MAX_NAME];
	struct kp_rsite sites[KP_MAX_SITES];
};
/* both take a plan kp_plan_check has passed */
/* 0; or EBUSY with KP_CLASH, the site, and "clashes with OWNER/NAME": a write may not touch bytes another plan checked or
   wrote, nor share a 64-byte line with another's write */
int kp_records_check(const struct kp_plan *p, struct kp_result *r);
struct kp_record *kp_records_add(const struct kp_plan *p);	/* NULL when the table is full */
void kp_records_drop(struct kp_record *rec);
struct kp_record *kp_records_find(uint64_t id);			/* NULL when no record in use has it; any number may be asked about */
int kp_records_held(void);					/* how many are in use */
#endif
