/* spec: docs/kernel-patch-library.md -- the library's calls. One runs at a time. */
#include <mach/mach_types.h>
#include <sys/types.h>
#include <sys/errno.h>
#include <sys/vnode.h>
#include <sys/param.h>
#include <sys/proc.h>
#include <string.h>
#include <kern/debug.h>
#include <kern/locks.h>
#include <kern/sched_prim.h>
#include <kern/thread.h>
#include "../kext/core.h"
#include "../kext/kresolve.h"
#include "kpatch.h"
#include "kpatch_kext.h"
#include "rules.h"
#include "apply.h"
#include "stub.h"

extern int printf(const char *, ...);
extern int snprintf(char *, size_t, const char *, ...);
/* platform: com.apple.kpi.unsupported exports delay (xnu-2422.115.4 osfmk/kern/clock.h, KERNEL_PRIVATE there) */
extern void delay(int usec);

static lck_grp_t *kp_grp;
static lck_mtx_t *kp_call_lock;		/* held for the whole of a call */
static lck_mtx_t *kp_done_lock;		/* held only around kp_res.done */

/* two more names, whose live addresses the library knows, fix the slide */
#define KP_OWN_NAMES 2
static struct {
	struct rk_sym want[KP_MAX_NAMES + KP_OWN_NAMES];
	uint64_t live[KP_MAX_NAMES + KP_OWN_NAMES];
	unsigned n;
	struct rk_kernel k;
	uint64_t slide;
	const char *why;
	int err;
	int done;
} kp_res;	/* under kp_call_lock */

/* a kernel thread of its own, so the kernel's credentials and the real root open the file, never the loading process's */
static void
kp_resolve_thread(void *arg, wait_result_t wr)
{
	(void)arg;
	(void)wr;
	kp_res.err = rk_resolve_live(kp_res.want, kp_res.live, kp_res.n, &kp_res.k, &kp_res.slide, &kp_res.why);
	lck_mtx_lock(kp_done_lock);
	kp_res.done = 1;
	thread_wakeup((event_t)&kp_res.done);
	lck_mtx_unlock(kp_done_lock);
}

static int
kp_run_resolver(void)
{
	thread_t t;
	vnode_t root = vfs_rootvnode();
	if (root == NULLVP) {
		kp_res.why = "the root filesystem is not mounted yet";
		return EAGAIN;
	}
	vnode_put(root);
	kp_res.done = 0;
	if (kernel_thread_start(kp_resolve_thread, NULL, &t) != KERN_SUCCESS) {
		kp_res.why = "cannot start the thread that reads the kernel file";
		return ENOMEM;
	}
	thread_deallocate(t);
	lck_mtx_lock(kp_done_lock);
	while (!kp_res.done)
		lck_mtx_sleep(kp_done_lock, LCK_SLEEP_DEFAULT, (event_t)&kp_res.done, THREAD_UNINT);
	lck_mtx_unlock(kp_done_lock);
	return kp_res.err;
}

static int
kp_resolve_locked(const char *const *names, uint64_t *live, size_t n, struct kp_kernel *k, char *why, size_t whylen)
{
	int err;
	memset(k, 0, sizeof *k);
	memset(&kp_res, 0, sizeof kp_res);	/* found is 0 for every name, whatever fails first */
	for (size_t i = 0; i < n; i++)
		kp_res.want[i].name = names[i];
	kp_res.want[n].name = "_printf";
	kp_res.live[n] = (uint64_t)(uintptr_t)&printf;
	kp_res.want[n + 1].name = "_panic";
	kp_res.live[n + 1] = (uint64_t)(uintptr_t)&panic;
	kp_res.n = (unsigned)n + KP_OWN_NAMES;
	kp_res.why = "unknown";
	err = kp_run_resolver();
	if (err == 0) {
		uint64_t text = kp_res.k.text_vmaddr + kp_res.slide;
		if ((err = kp_live_data((const void *)(uintptr_t)text, &k->data, &k->data_size)) != 0) {
			kp_res.why = "the running kernel's header has no usable __DATA,__data";
		} else {
			memcpy(k->uuid, kp_res.k.uuid, sizeof k->uuid);
			k->slide = kp_res.slide;
			k->text = text;
			k->text_size = kp_res.k.text_vmsize;
		}
	}
	return kp_resolve_result(err, kp_res.why, kp_res.want, n, kp_res.slide, live, why, whylen);
}

__attribute__((visibility("default"))) int
kp_resolve(const char *const *names, uint64_t *live, size_t n, struct kp_kernel *k, char *why, size_t whylen)
{
	int err;
	if (n > KP_MAX_NAMES || k == NULL || (n != 0 && live == NULL) || !kp_names_ok(names, n)) {
		for (size_t i = 0; live != NULL && i < n; i++)
			live[i] = 0;
		if (why != NULL)
			snprintf(why, whylen, "at most %d names, none NULL or empty, and somewhere to put the answers", KP_MAX_NAMES);
		return EINVAL;
	}
	lck_mtx_lock(kp_call_lock);
	err = kp_resolve_locked(names, live, n, k, why, whylen);
	lck_mtx_unlock(kp_call_lock);
	return err;
}

/* The running kernel as the library itself found it, once: no caller's word is taken for it. Under kp_call_lock. */
static struct kp_kernel kp_self;
static int kp_self_known;

__attribute__((visibility("default"))) int
kp_apply(const struct kp_plan *plan, struct kp_handle **h, struct kp_result *r)
{
	int err = 0;
	uint64_t id = 0;
	if (h != NULL)
		*h = NULL;
	if (r != NULL) {
		memset(r, 0, sizeof *r);	/* KP_REFUSED */
		r->site = KP_NO_SITE;
	}
	if (plan == NULL || h == NULL || r == NULL)
		return EINVAL;
	lck_mtx_lock(kp_call_lock);
	if (!kp_self_known) {
		static const char *const names[1] = { "_thread_exception_return" };
		err = kp_resolve_locked(names, &kp_leave_env.exception_return, 1, &kp_self, r->why, sizeof r->why);
		if (err == ESRCH)	/* only a hook whose original never returns needs it: apply.c refuses that one */
			err = kp_resolve_locked(NULL, NULL, 0, &kp_self, r->why, sizeof r->why);
		kp_self_known = err == 0;
	}
	err = err != 0 ? EINVAL : kp_apply_locked(plan, &kp_self, &id, r);	/* unresolved: KP_REFUSED, which is 0 */
	lck_mtx_unlock(kp_call_lock);
	*h = (struct kp_handle *)(uintptr_t)id;
	return err;
}

__attribute__((visibility("default"))) int
kp_restore(struct kp_handle *h, struct kp_result *r)
{
	int err;
	if (r == NULL)
		return EINVAL;
	memset(r, 0, sizeof *r);
	lck_mtx_lock(kp_call_lock);
	err = kp_restore_locked((uint64_t)(uintptr_t)h, r);
	lck_mtx_unlock(kp_call_lock);
	return err;
}

void
kp_nap(void)
{
	struct timespec ts = { 0, 10 * 1000 * 1000 };
	(void)msleep(&kp_self, NULL, PWAIT, "kpdrain", &ts);
}

int
kp_start(void)
{
	if ((kp_grp = lck_grp_alloc_init("RecaulkPatch", LCK_GRP_ATTR_NULL)) == NULL)
		return ENOMEM;
	kp_call_lock = lck_mtx_alloc_init(kp_grp, LCK_ATTR_NULL);
	kp_done_lock = lck_mtx_alloc_init(kp_grp, LCK_ATTR_NULL);
	if (kp_call_lock != NULL && kp_done_lock != NULL)
		return 0;
	if (kp_call_lock != NULL)
		lck_mtx_free(kp_call_lock, kp_grp);
	if (kp_done_lock != NULL)
		lck_mtx_free(kp_done_lock, kp_grp);
	lck_grp_free(kp_grp);
	return ENOMEM;
}

int
kp_stop(void)
{
	int held;
	lck_mtx_lock(kp_call_lock);
	held = kp_records_held() != 0 || kp_stubs_reached();	/* a thread may yet come to a stub, from a site read long ago */
	lck_mtx_unlock(kp_call_lock);
	if (held)
		return EBUSY;
	/* the resolver thread wakes its caller while it still runs this kext's code (the unlock, its return); give it time
	   to leave before the kext's memory goes */
	delay(100 * 1000);
	lck_mtx_free(kp_call_lock, kp_grp);
	lck_mtx_free(kp_done_lock, kp_grp);
	lck_grp_free(kp_grp);
	return 0;
}
