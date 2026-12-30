/* spec: docs/kernel-patch-library.md -- the one place that writes to the kernel: every CPU parked, all sites compared, then
   all written or none */
#ifndef RECAULK_KPATCH_PARK_H
#define RECAULK_KPATCH_PARK_H
#include "kpatch.h"

/* dst holds expect[0..len); src[0..write_len) goes to dst + write_off. write_len 0 only compares. */
struct kp_op {
	uint8_t *dst;
	const uint8_t *expect, *src;
	uint32_t len, write_off, write_len;
	uint32_t is_data;		/* a writable page: CR0.WP is left alone for it */
	kp_handler_t volatile *arm;	/* not NULL: gets handler once every site is written, before any CPU leaves */
	kp_handler_t handler;
};
/* the most CPUs it has room for */
#define KP_MAX_CPUS 64

/* 0 with KP_APPLIED, and only then has anything been written; else EALREADY KP_HELD, EAGAIN KP_CPUS, ESRCH KP_DIFFERS (site is
   the first that differs), EINVAL KP_REFUSED. One at a time: the caller holds the library's lock. */
int kp_park_write(const struct kp_op *ops, uint32_t n, struct kp_result *r);
#endif
