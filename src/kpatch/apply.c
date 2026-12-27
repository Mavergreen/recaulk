/* spec: docs/kernel-patch-library.md -- applying a plan and putting its bytes back. The caller holds the library's lock, which
   guards the scratch below too. */
#include <stdint.h>
#include <sys/types.h>
#include <sys/errno.h>
#include <string.h>
#include "apply.h"
#include "park.h"
#include "stub.h"

extern int snprintf(char *, size_t, const char *, ...);

/* what goes to park.c; not on the stack, which is 16 KiB in the kernel */
static struct kp_op kp_ops[KP_MAX_SITES];
static uint8_t kp_now[KP_MAX_SITES][KP_MAX_LEN];

static int kp_reached;

/* 500 naps, 5 seconds, for all of a plan's hooks: the kernel holds its kext lock while a kext stops */
#define KP_DRAIN_NAPS 500

static int
kp_say(struct kp_result *r, uint32_t state, uint32_t site, int err, const char *why)
{
	r->state = state;
	r->site = site;
	snprintf(r->why, sizeof r->why, "%s", why);
	return err;
}

static void
kp_op_of(struct kp_op *op, const struct kp_rsite *s, const uint8_t *expect, const uint8_t *src)
{
	op->dst = (uint8_t *)(uintptr_t)s->addr;
	op->expect = expect;
	op->src = src;
	op->len = s->len;
	op->write_off = s->write_off;
	op->write_len = s->write_len;
	op->is_data = s->kind == KP_DATA_PTR || s->kind == KP_HOOK_PTR;
	op->arm = NULL;
	op->handler = NULL;
}

static int
kp_hooked(const struct kp_rsite *s)
{
	return s->kind == KP_HOOK_CALL || s->kind == KP_HOOK_PTR;
}

/* gives site i its stub, and makes the bytes that reach it. NULL, or why it cannot */
static const char *
kp_hook_bytes(struct kp_rsite *s)
{
	uint64_t to;
	unsigned n;

	if ((s->flags & KP_ORIGINAL_NEVER_RETURNS) != 0 && kp_leave_env.exception_return == 0)
		return "nothing may return there, and this kernel's thread_exception_return is unknown";
	if (kp_stub_get(s->addr + s->write_off, s->original, s->flags, &n) != 0)
		return "the library has no stub left";
	s->stub = n;
	to = kp_stub_entry(n);
	if (s->kind == KP_HOOK_PTR) {
		memcpy(s->replace, &to, 8);
	} else {
		int64_t disp = (int64_t)(to - (s->addr + s->write_off + 4));
		int32_t d = (int32_t)disp;
		if (d != disp)
			return "too far from the library for a call";
		memcpy(s->replace, &d, 4);
	}
	return NULL;
}

int
kp_stubs_reached(void)
{
	return kp_reached;
}

int
kp_apply_locked(const struct kp_plan *plan, const struct kp_kernel *k, uint64_t *h, struct kp_result *r)
{
	int err;
	uint32_t hook = KP_NO_SITE;	/* the first */
	struct kp_record *rec;

	*h = 0;
	if ((err = kp_plan_check(plan, k, r)) != 0 || (err = kp_records_check(plan, r)) != 0)
		return err;
	if ((rec = kp_records_add(plan)) == NULL)
		return kp_say(r, KP_REFUSED, KP_NO_SITE, EINVAL, "the library has no room for another plan");
	kp_leave_env.text = k->text;
	kp_leave_env.text_size = k->text_size;
	/* from the record, never the caller's memory: it is wired, and nobody else changes it */
	for (uint32_t i = 0; i < rec->nsites; i++) {
		struct kp_rsite *s = &rec->sites[i];
		const char *bad = kp_hooked(s) ? kp_hook_bytes(s) : NULL;
		if (bad != NULL) {
			kp_records_drop(rec);
			return kp_say(r, KP_REFUSED, i, EINVAL, bad);
		}
		kp_op_of(&kp_ops[i], s, s->expect, s->replace);
		if (kp_hooked(s)) {
			kp_ops[i].arm = &kp_stubs[s->stub].handler;
			kp_ops[i].handler = s->handler;
			if (hook == KP_NO_SITE)
				hook = i;
		}
	}
	err = kp_park_write(kp_ops, rec->nsites, r);
	if (err == EALREADY && hook != KP_NO_SITE)
		err = kp_say(r, KP_DIFFERS, hook, ESRCH, "it reaches a stub already, and no plan says so");
	if (err != 0) {
		kp_records_drop(rec);
		return err;
	}
	kp_reached |= hook != KP_NO_SITE;
	*h = rec->id;
	return 0;
}

/* The kernel's bytes are back and the handlers gone; waits until the last thread is out of them. */
static int
kp_drain(struct kp_record *rec, struct kp_result *r)
{
	uint32_t i = 0;
	for (int naps = 0;; naps++) {
		/* a stub once seen quiet stays so: its handler is gone */
		while (i < rec->nsites && (!kp_hooked(&rec->sites[i]) || kp_stub_quiet(rec->sites[i].stub)))
			i++;
		if (i == rec->nsites)
			break;
		if (naps == KP_DRAIN_NAPS)
			return kp_say(r, KP_DRAINING, i, EBUSY, "the kernel's bytes are back, but a thread is still in the handler");
		kp_nap();
	}
	kp_records_drop(rec);
	return kp_say(r, KP_RESTORED, KP_NO_SITE, 0, "");
}

int
kp_restore_locked(uint64_t h, struct kp_result *r)
{
	int err;
	struct kp_record *rec = kp_records_find(h);

	if (rec == NULL)
		return kp_say(r, KP_REFUSED, KP_NO_SITE, EINVAL, "no such plan is applied");
	if (rec->leave == KP_NEVER)
		return kp_say(r, KP_REFUSED, KP_NO_SITE, EINVAL, "the plan never leaves");
	if (rec->draining)
		return kp_drain(rec, r);
	for (uint32_t i = 0; i < rec->nsites; i++) {
		const struct kp_rsite *s = &rec->sites[i];
		memcpy(kp_now[i], s->expect, s->len);
		memcpy(kp_now[i] + s->write_off, s->replace, s->write_len);
		kp_op_of(&kp_ops[i], s, kp_now[i], s->expect + s->write_off);
	}
	err = kp_park_write(kp_ops, rec->nsites, r);
	if (err == EALREADY)
		return kp_say(r, KP_DIFFERS, KP_NO_SITE, ESRCH, "the kernel's own bytes are back already, and not by this library");
	if (err != 0)
		return err;
	for (uint32_t i = 0; i < rec->nsites; i++)
		if (kp_hooked(&rec->sites[i]))
			kp_stub_clear(rec->sites[i].stub);
	rec->draining = 1;
	return kp_drain(rec, r);
}
