/* spec: docs/kernel-patch-library.md -- applying a plan and putting its bytes back. The caller holds the library's lock, which
   guards the scratch below too. */
#include <stdint.h>
#include <sys/types.h>
#include <sys/errno.h>
#include <string.h>
#include "apply.h"
#include "park.h"

extern int snprintf(char *, size_t, const char *, ...);

/* what goes to park.c; not on the stack, which is 16 KiB in the kernel */
static struct kp_op kp_ops[KP_MAX_SITES];
static uint8_t kp_now[KP_MAX_SITES][KP_MAX_LEN];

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
}

int
kp_apply_locked(const struct kp_plan *plan, const struct kp_kernel *k, struct kp_record **out, struct kp_result *r)
{
	int err;
	struct kp_record *rec;

	*out = NULL;
	if ((err = kp_plan_check(plan, k, r)) != 0 || (err = kp_records_check(plan, r)) != 0)
		return err;
	for (uint32_t i = 0; i < plan->nsites; i++)
		if (plan->sites[i].kind == KP_HOOK_CALL || plan->sites[i].kind == KP_HOOK_PTR)
			return kp_say(r, KP_REFUSED, i, EINVAL, "this version of the library has no hooks yet");
	if ((rec = kp_records_add(plan)) == NULL)
		return kp_say(r, KP_REFUSED, KP_NO_SITE, EINVAL, "the library has no room for another plan");
	/* from the record, never the caller's memory: it is wired, and nobody else changes it */
	for (uint32_t i = 0; i < rec->nsites; i++)
		kp_op_of(&kp_ops[i], &rec->sites[i], rec->sites[i].expect, rec->sites[i].replace);
	if ((err = kp_park_write(kp_ops, rec->nsites, r)) != 0) {
		kp_records_drop(rec);
		return err;
	}
	*out = rec;
	return 0;
}

int
kp_restore_locked(struct kp_record *rec, struct kp_result *r)
{
	int err;

	if (!kp_records_has(rec))
		return kp_say(r, KP_REFUSED, KP_NO_SITE, EINVAL, "no such plan is applied");
	if (rec->leave == KP_NEVER)
		return kp_say(r, KP_REFUSED, KP_NO_SITE, EINVAL, "the plan never leaves");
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
	kp_records_drop(rec);
	r->state = KP_RESTORED;
	return 0;
}
