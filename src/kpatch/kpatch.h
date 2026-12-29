/* spec: docs/kernel-patch-library.md -- RecaulkPatch.kext's interface: the only header a kext that uses it includes.
   Name dev.mavergreen.recaulk.patch in OSBundleLibraries. Thread context only, interrupts on, no spin lock held. */
#ifndef RECAULK_KPATCH_H
#define RECAULK_KPATCH_H
#include <sys/types.h>
#include <stdint.h>

#define KP_MAX_NAMES 64

/* the running kernel; text and data (the section __DATA,__data) are live addresses */
struct kp_kernel {
	uint8_t uuid[16];
	uint64_t slide;
	uint64_t text, text_size;
	uint64_t data, data_size;
};
_Static_assert(sizeof(struct kp_kernel) == 56, "kexts compile this in: a changed size is a new interface");

/* Gives live[i], the running address of names[i] (a symbol of /mach_kernel, with its underscore), and k. 0; or an errno,
   with every live[i] 0 and the reason in why: ESRCH when a name is not in the kernel (or its header gives no
   __DATA,__data), EINVAL for more than KP_MAX_NAMES, or for a name that is NULL or empty.
   It reads /mach_kernel, on a kernel thread of its own, and waits for that. */
int kp_resolve(const char *const *names, uint64_t *live, size_t n, struct kp_kernel *k, char *why, size_t whylen);

/* ---- a plan: what a kext wants written, all of it or none. In every enum 0 is a mistake or the safest answer, so a
   forgotten field is refused or harmless. ---- */
#define KP_ABI 1u
#define KP_MAX_SITES 16
#define KP_MAX_LEN 64		/* bytes checked at one site */
#define KP_MAX_OWNER 32		/* these two with their ending 0 */
#define KP_MAX_NAME 48

enum {	/* kind */
	KP_BAD,
	KP_CHECK,		/* compared, never written; in the kernel's __TEXT or __DATA,__data */
	KP_TEXT,		/* bytes of __TEXT */
	KP_DATA_PTR,		/* one aligned pointer in __DATA,__data */
	KP_HOOK_CALL,		/* the displacement of an e8 call, pointed at a stub of the library's */
	KP_HOOK_PTR		/* a pointer in __DATA,__data, likewise */
};
enum {	/* span: why no thread can resume, or return, inside the bytes written */
	KP_NO_REASON,		/* for a KP_CHECK only */
	KP_ONE_INSN,		/* they lie in one old instruction, whose start stays one; if the plan can be restored, the
				   reverse holds too */
	KP_INTRS_OFF,		/* they only run with interrupts off, and call nothing that turns them on, blocks or switches */
	KP_UNREACHED,		/* NOPs after a ret, which nothing branches to; for a KP_NEVER plan only */
	KP_POINTER		/* not code */
};
enum {	/* leave: how the kext may unload */
	KP_NEVER,
	KP_LEAVE_INTRS_OFF,	/* all it added runs with interrupts off, from the patched instruction to the return */
	KP_LEAVE_STUBS,		/* every write is a hook, and the library's stubs count who is inside */
	KP_LEAVE_KERNEL_ONLY	/* no hooks, and what it wrote uses only the kernel's own code and data, never the kext's; the
				   library can check that of a pointer, but not of an instruction */
};
enum {	/* state */
	KP_REFUSED,		/* a bad plan, or one for another kernel; or the library cannot take it now: why says so */
	KP_APPLIED,
	KP_HELD,		/* every site already holds the replacement; nothing written */
	KP_CPUS,		/* not every CPU was running; nothing written, try again */
	KP_DIFFERS,		/* site holds other bytes; nothing written */
	KP_CLASH,		/* another plan has the bytes; why names it */
	KP_RESTORED,
	KP_DRAINING		/* the kernel's bytes are back, but a thread may still be in a handler */
};
#define KP_ORIGINAL_NEVER_RETURNS 1u	/* site flags: what is hooked never returns to its caller */
#define KP_NO_SITE 0xffffffffu		/* result.site when no one site is to blame */

enum { KP_PASS, KP_RETURN, KP_LEAVE };	/* answer */
/* What a handler gets, on its thread's own stack. Every "in" field is a copy: writing one changes nothing. */
struct kp_call {
	uint64_t arg[6];			/* in: rdi, rsi, rdx, rcx, r8, r9 */
	uint64_t rbx, rbp, r12, r13, r14, r15;	/* in */
	const uint64_t *stack;			/* in: stack[0] is the seventh argument */
	uint64_t answer;			/* out: KP_PASS unless set */
	uint64_t value;				/* out: what KP_RETURN returns */
	uint64_t leave_to, leave_arg[3];	/* out: KP_LEAVE's kernel function and its arguments */
};
/* KP_RETURN where the original never returns, KP_LEAVE where it does, a leave_to outside the kernel's __TEXT, or any other
   answer: all are KP_PASS. */
typedef void (*kp_handler_t)(struct kp_call *);

/* The kernel holds expect[0..len) at addr; replace[0..write_len) goes to addr + write_off, inside those. A hook gives a
   handler and the original function instead of replace. */
struct kp_site {
	uint32_t kind, span, flags;
	const char *name;
	uint64_t addr;				/* live */
	const uint8_t *expect;
	uint32_t len;
	const uint8_t *replace;
	uint32_t write_off, write_len;
	kp_handler_t handler;
	uint64_t original;			/* live */
};
struct kp_plan {
	uint32_t abi, leave;
	const char *owner, *name;
	uint8_t uuid[16];			/* the kernel it was written for */
	const struct kp_site *sites;
	uint32_t nsites;
};
struct kp_result {
	uint32_t state, site;
	char why[96];
};
_Static_assert(sizeof(struct kp_call) == 152 && __builtin_offsetof(struct kp_call, stack) == 96
    && __builtin_offsetof(struct kp_call, leave_arg) == 128, "kexts compile this in");
_Static_assert(sizeof(struct kp_site) == 80 && __builtin_offsetof(struct kp_site, expect) == 32
    && __builtin_offsetof(struct kp_site, write_off) == 56 && __builtin_offsetof(struct kp_site, original) == 72,
    "kexts compile this in");
_Static_assert(sizeof(struct kp_plan) == 56 && __builtin_offsetof(struct kp_plan, uuid) == 24
    && __builtin_offsetof(struct kp_plan, sites) == 40, "kexts compile this in");
_Static_assert(sizeof(struct kp_result) == 104, "kexts compile this in");

struct kp_handle;	/* a number, not an address: once restored it names nothing, ever */
/* The library has room for 32 plans, and for 32 hooked places until the next restart. A place, its original and its flags take
   one for good, even when the plan is then refused; the same three again take no other. */
/* One plan, in one stop of every CPU: all of it or none. 0 with KP_APPLIED and *h; otherwise nothing was written, *h is NULL,
   and the errno goes with r->state: EINVAL KP_REFUSED, EALREADY KP_HELD, EAGAIN KP_CPUS, ESRCH KP_DIFFERS, EBUSY KP_CLASH.
   The library keeps its own copy of the plan. Make this the last step of the kext's start that can fail: a kext
   whose start fails is unloaded without its stop, and the kernel would jump into its freed memory. */
int kp_apply(const struct kp_plan *plan, struct kp_handle **h, struct kp_result *r);
/* Puts back the kernel's bytes, all or none. 0 with KP_RESTORED, and h is gone; otherwise the plan stands, h is still good,
   and the kext must refuse to stop: EINVAL KP_REFUSED (a KP_NEVER plan, or no such handle), EAGAIN KP_CPUS, ESRCH
   KP_DIFFERS (the kernel no longer holds what the plan wrote, or what a KP_CHECK or the bytes around a write should be).
   For a plan with hooks also EBUSY KP_DRAINING: the kernel's bytes are back and no thread will enter the handlers again, but
   after 5 seconds one is still inside. The kext must refuse to stop, keep all its handlers use, and call again later. */
int kp_restore(struct kp_handle *h, struct kp_result *r);
#endif
