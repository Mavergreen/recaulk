/* spec: README.md "The kernel-fixes kext" -- kernel text is written with every CPU parked: mp_rendezvous_no_intrs
   (com.apple.kpi.unsupported) runs the action on each CPU with interrupts off and returns only once every CPU has
   finished it (xnu-2422.115.4 osfmk/i386/mp.c, mp_rendezvous: entry, action and exit barriers). The first CPU in
   writes, with its CR0.WP cleared and restored, each step checked; the rest wait at the exit barrier, so no CPU
   runs the bytes while they change. */
#include <sys/types.h>
#include <sys/errno.h>
#include <string.h>
#include <mach/mach_types.h>
#include <i386/proc_reg.h>
#include <kern/debug.h>
#include "kfix.h"

extern void mp_rendezvous_no_intrs(void (*action)(void *), void *arg);

#define KF_CR0_WP 0x00010000UL

struct kf_write {
	const struct kf_write_op *ops;
	size_t nops;
	int claimed;
	int err;
};

static void
kf_write_one(const struct kf_write_op *op)
{
	if (op->len == 1) {
		uint8_t v;
		memcpy(&v, op->src, 1);
		*(volatile uint8_t *)op->dst = v;
	} else if (op->len == 2) {
		uint16_t v;
		memcpy(&v, op->src, 2);
		*(volatile uint16_t *)op->dst = v;
	} else if (op->len == 4) {
		uint32_t v;
		memcpy(&v, op->src, 4);
		*(volatile uint32_t *)op->dst = v;	/* one store: a call's displacement or 4-byte instruction */
	} else {
		memcpy(op->dst, op->src, op->len);
	}
}

static void
kf_write_action(void *arg)
{
	struct kf_write *w = arg;
	if (__atomic_exchange_n(&w->claimed, 1, __ATOMIC_ACQ_REL) != 0)
		return;
	uintptr_t cr0 = get_cr0();
	if (!(cr0 & KF_CR0_WP)) {
		w->err = EIO;	/* the kernel runs with WP set; anything else is not the kernel this was written for */
		return;
	}
	set_cr0(cr0 & ~KF_CR0_WP);
	if (get_cr0() & KF_CR0_WP) {
		w->err = EIO;
		return;
	}
	for (size_t i = 0; i < w->nops; i++)
		kf_write_one(&w->ops[i]);
	set_cr0(get_cr0() | KF_CR0_WP);
	if (!(get_cr0() & KF_CR0_WP))
		panic(KF_LOG "CR0.WP would not set again after writing kernel text");
	for (size_t i = 0; i < w->nops; i++) {
		if (memcmp(w->ops[i].dst, w->ops[i].src, w->ops[i].len) != 0) {
			w->err = EIO;
			return;
		}
	}
	w->err = 0;
}

int
kf_write_texts(const struct kf_write_op *ops, size_t nops)
{
	if (nops == 0 || ops == NULL)
		return EINVAL;
	for (size_t i = 0; i < nops; i++)
		if (ops[i].dst == NULL || ops[i].src == NULL || ops[i].len == 0)
			return EINVAL;
	struct kf_write w = { ops, nops, 0, EIO };
	mp_rendezvous_no_intrs(kf_write_action, &w);
	return w.err;
}

int
kf_write_text(void *dst, const void *src, size_t len)
{
	struct kf_write_op op = { dst, src, len };
	return kf_write_texts(&op, 1);
}
