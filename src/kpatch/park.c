/* spec: docs/kernel-patch-library.md -- the one place that writes to the kernel. mp_rendezvous runs setup on each CPU, waits
   for all at a barrier, runs action on each, waits again, and runs teardown (xnu-2422.115.4 osfmk/i386/mp.c). It waits only
   for the CPUs that are running, and another could start meanwhile, so setup counts them against all there are. The first CPU
   into the action compares and writes; the rest spin until it is done, on every path, and none leaves before it has
   run a serializing instruction. */
#include <sys/types.h>
#include <sys/errno.h>
#include <string.h>
#include "park.h"
#include "park_cpu.h"

extern int snprintf(char *, size_t, const char *, ...);

#define KP_CR0_WP 0x10000ul

struct kp_park {
	const struct kp_op *ops;
	uint32_t n, state, site;
	const char *why;
	unsigned arrived, writer, done;
	boolean_t saved[KP_MAX_CPUS];	/* by CPU: whether interrupts were on */
};

static void
kp_park_setup(void *arg)
{
	struct kp_park *p = arg;
	/* off before the count: a timer interrupting a counted CPU would run kernel code during the write */
	boolean_t was = ml_set_interrupts_enabled(FALSE);
	p->saved[cpu_number()] = was;
	__atomic_fetch_add(&p->arrived, 1, __ATOMIC_SEQ_CST);
}

static void
kp_park_teardown(void *arg)
{
	struct kp_park *p = arg;
	(void)ml_set_interrupts_enabled(p->saved[cpu_number()]);
}

/* the site holds what it should: before the write, or after it */
static int
kp_holds(const struct kp_op *op, int after)
{
	const volatile uint8_t *at = op->dst;
	for (uint32_t i = 0; i < op->len; i++) {
		int written = after && i >= op->write_off && i - op->write_off < op->write_len;
		if (at[i] != (written ? op->src[i - op->write_off] : op->expect[i]))
			return 0;
	}
	return 1;
}

/* platform: 1, 2, 4 or 8 bytes inside one 64-byte line are one store, seen whole (Intel SDM vol. 3, 8.1.1) */
static void
kp_store(const struct kp_op *op)
{
	uint8_t *d = op->dst + op->write_off;
	uint32_t n = op->write_len;
	if (((uintptr_t)d & 63) + n <= 64) {
		uint16_t v2;
		uint32_t v4;
		uint64_t v8;
		switch (n) {
		case 2: memcpy(&v2, op->src, 2); *(volatile uint16_t *)(void *)d = v2; return;
		case 4: memcpy(&v4, op->src, 4); *(volatile uint32_t *)(void *)d = v4; return;
		case 8: memcpy(&v8, op->src, 8); *(volatile uint64_t *)(void *)d = v8; return;
		default: break;
		}
	}
	for (uint32_t i = 0; i < n; i++)
		*(volatile uint8_t *)(d + i) = op->src[i];
}

/* the writer's part; its caller sets done, whatever this returns */
static uint32_t
kp_compare_and_write(struct kp_park *p)
{
	uint32_t i, held = 0;
	int text = 0;
	unsigned long cr0 = 0;

	if (p->arrived != real_ncpus)
		return KP_CPUS;
	p->site = KP_NO_SITE;
	for (i = 0; i < p->n; i++) {
		if (!kp_holds(&p->ops[i], 0) && p->site == KP_NO_SITE)
			p->site = i;
		held += (uint32_t)kp_holds(&p->ops[i], 1);
		text |= p->ops[i].write_len != 0 && !p->ops[i].is_data;
	}
	if (p->site != KP_NO_SITE) {
		if (held != p->n)
			return KP_DIFFERS;
		p->site = KP_NO_SITE;
		return KP_HELD;
	}
	if (text) {
		cr0 = kp_get_cr0();
		if (!(cr0 & KP_CR0_WP)) {
			p->why = "the kernel runs with CR0.WP clear, which 10.9 never does";
			return KP_REFUSED;
		}
		kp_set_cr0(cr0 & ~KP_CR0_WP);
		if (kp_get_cr0() & KP_CR0_WP) {
			p->why = "CR0.WP would not clear";
			return KP_REFUSED;
		}
	}
	for (i = 0; i < p->n; i++)
		if (p->ops[i].write_len != 0)
			kp_store(&p->ops[i]);
	if (text) {
		kp_set_cr0(cr0);
		if (!(kp_get_cr0() & KP_CR0_WP))
			panic("RecaulkPatch: CR0.WP would not set again after a write to kernel text");
	}
	for (i = 0; i < p->n; i++)
		if (!kp_holds(&p->ops[i], 1))
			panic("RecaulkPatch: the write at %p did not take, so the kernel's text is unknown", (void *)p->ops[i].dst);
	/* together, and only now: a handler live before a refused write could be entered by a thread late at its stub, and its
	   kext would be unloaded under it */
	for (i = 0; i < p->n; i++)
		if (p->ops[i].arm != NULL)
			__atomic_store_n(p->ops[i].arm, p->ops[i].handler, __ATOMIC_SEQ_CST);
	return KP_APPLIED;
}

static void
kp_park_action(void *arg)
{
	struct kp_park *p = arg;
	if (__atomic_exchange_n(&p->writer, 1, __ATOMIC_SEQ_CST) == 0) {
		p->state = kp_compare_and_write(p);
		__atomic_store_n(&p->done, 1, __ATOMIC_SEQ_CST);
	} else {
		while (__atomic_load_n(&p->done, __ATOMIC_SEQ_CST) == 0)
			kp_pause();
	}
	kp_serialize();
}

int
kp_park_write(const struct kp_op *ops, uint32_t n, struct kp_result *r)
{
	struct kp_park p;
	unsigned cpus = real_ncpus;

	memset(&p, 0, sizeof p);
	p.ops = ops;
	p.n = n;
	p.state = KP_REFUSED;
	p.site = KP_NO_SITE;
	p.why = "";
	r->why[0] = '\0';
	if (cpus > KP_MAX_CPUS) {
		r->state = KP_REFUSED;
		r->site = KP_NO_SITE;
		snprintf(r->why, sizeof r->why, "%u CPUs, and the library has room for %d", cpus, KP_MAX_CPUS);
		return EINVAL;
	}
	mp_rendezvous(kp_park_setup, kp_park_action, kp_park_teardown, &p);
	r->state = p.state;
	r->site = p.site;
	switch (p.state) {
	case KP_APPLIED:
		return 0;
	case KP_HELD:
		snprintf(r->why, sizeof r->why, "every site already holds the replacement");
		return EALREADY;
	case KP_CPUS:
		snprintf(r->why, sizeof r->why, "%u of %u CPUs were running", p.arrived, cpus);
		return EAGAIN;
	case KP_DIFFERS:
		snprintf(r->why, sizeof r->why, "the kernel holds other bytes there");
		return ESRCH;
	default:
		snprintf(r->why, sizeof r->why, "%s", p.why);
		return EINVAL;
	}
}
