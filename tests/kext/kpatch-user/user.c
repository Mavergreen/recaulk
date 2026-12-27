/* spec: tests/kpatch-runtime-test.sh -- dev.mavergreen.recaulk.test.kpatch-user is a product that patches the kernel through
   RecaulkPatch.kext and unloads again. Writing a word to the sysctl debug.recaulk_kpatch_user does one thing; reading it
   gives the last answer and the kernel's bytes now, as name=value words. Never loaded outside a disposable 10.9 guest.
   Built with USER_FAIL_START, its start fails before it applies anything; with USER_FAIL_AFTER, it breaks the library's
   rule and fails after; with USER_APPLY_AT_START, it applies one plan and then a bad one; USER_LEAVE replaces the plans'
   way to leave. */
#include <mach/mach_types.h>
#include <mach/kmod.h>
#include <sys/types.h>
#include <sys/errno.h>
#include <sys/sysctl.h>
#include <string.h>
#include "kpatch.h"
#include "park_cpu.h"
#include "plans.h"

extern int printf(const char *, ...);
extern int snprintf(char *, size_t, const char *, ...);

#ifndef USER_LEAVE
#define USER_LEAVE KP_LEAVE_KERNEL_ONLY
#endif

static const uint8_t attach_old[] = { ATTACH_OLD }, attach_new[] = { ATTACH_NEW };
static const uint8_t call_old[] = { CALL_OLD }, call_new[] = { CALL_NEW };
static const uint8_t result_old[] = { RESULT_OLD }, result_new[] = { RESULT_NEW };
#define SITE(n, OFF) { .kind = KP_TEXT, .span = KP_ONE_INSN, .name = #n, .expect = n##_old, .len = sizeof n##_old, \
	.replace = n##_new, .write_off = OFF, .write_len = sizeof n##_new }
static struct kp_site attach[1] = { SITE(attach, ATTACH_OFF) };
static struct kp_site restart[2] = { SITE(call, CALL_OFF), SITE(result, RESULT_OFF) };
static struct kp_plan plans[2] = {
	{ .abi = KP_ABI, .leave = USER_LEAVE, .owner = "kpatch-user", .name = "attach", .uuid = { UUID_13F1911 },
	    .sites = attach, .nsites = 1 },
	{ .abi = KP_ABI, .leave = USER_LEAVE, .owner = "kpatch-user", .name = "restart", .uuid = { UUID_13F1911 },
	    .sites = restart, .nsites = 2 },
};
static struct kp_handle *held[2];
static struct kp_result last;
static int last_err;

/* a byte the library checks and nothing runs: mov edx, r15d's first, in the panic's arguments. Behind the library's back */
static void
flip(void)
{
	volatile uint8_t *p = (volatile uint8_t *)(uintptr_t)(restart[0].addr + 14);
	boolean_t on = ml_set_interrupts_enabled(FALSE);
	unsigned long cr0 = kp_get_cr0();
	kp_set_cr0(cr0 & ~0x10000ul);
	*p ^= 1;
	kp_set_cr0(cr0);
	ml_set_interrupts_enabled(on);
}

static int
act(const char *word)
{
	int n = strcmp(word, "apply1") == 0 || strcmp(word, "restore1") == 0;
	if (strcmp(word, "flip") == 0) {
		flip();
		return 0;
	}
	if (strcmp(word, n ? "apply1" : "apply0") == 0) {
		struct kp_handle *h;
		last_err = kp_apply(&plans[n], &h, &last);
		if (last_err == 0)
			held[n] = h;
		return 0;
	}
	if (strcmp(word, n ? "restore1" : "restore0") == 0) {
		last_err = kp_restore(held[n], &last);
		if (last_err == 0)
			held[n] = NULL;
		return 0;
	}
	return EINVAL;
}

static int
user_sysctl SYSCTL_HANDLER_ARGS
{
	const uint8_t *a = (const uint8_t *)(uintptr_t)(attach[0].addr + ATTACH_OFF);
	const uint8_t *c = (const uint8_t *)(uintptr_t)(restart[0].addr + CALL_OFF);
	const uint8_t *r = (const uint8_t *)(uintptr_t)(restart[1].addr + RESULT_OFF);
	char buf[256];
	int err;

	(void)arg1;
	(void)arg2;
	snprintf(buf, sizeof buf, "err=%d state=%u site=%u attach=%02x call=%02x%02x%02x%02x result=%02x%02x%02x why=%s", last_err,
	    last.state, last.site, a[0], c[0], c[1], c[2], c[3], r[0], r[1], r[2], last.why);
	err = sysctl_handle_string(oidp, buf, sizeof buf, req);
	if (err != 0 || !req->newptr)
		return err;
	return act(buf);
}
/* not CTLFLAG_LOCKED, so the kernel runs one at a time; the test never uses it while it unloads the kext */
SYSCTL_PROC(_debug, OID_AUTO, recaulk_kpatch_user, CTLTYPE_STRING | CTLFLAG_RW, NULL, 0, user_sysctl, "A", "");

static kern_return_t
user_start(kmod_info_t *ki, void *data)
{
	static const char *const names[2] = { "_kevent_register", "_kqueue_scan" };
	uint64_t live[2];
	struct kp_kernel k;
	char why[96] = "";

	(void)ki;
	(void)data;
	if (kp_resolve(names, live, 2, &k, why, sizeof why) != 0) {
		printf("RecaulkPatchUser: %s\n", why);
		return KERN_FAILURE;
	}
	attach[0].addr = live[0] + ATTACH_FROM_KEVENT_REGISTER;
	restart[0].addr = live[1] + CALL_FROM_KQUEUE_SCAN;
	restart[1].addr = live[1] + RESULT_FROM_KQUEUE_SCAN;
#ifdef USER_FAIL_START
	return KERN_FAILURE;
#endif
#ifdef USER_FAIL_AFTER
	act("apply0");
	printf("RecaulkPatchUser: failing after err=%d state=%u %s\n", last_err, last.state, last.why);
	return KERN_FAILURE;
#endif
	sysctl_register_oid(&sysctl__debug_recaulk_kpatch_user);
#ifdef USER_APPLY_AT_START
	/* the library's rule: once a plan is applied, start succeeds, whatever becomes of the next */
	act("apply0");
	if (last_err == 0) {
		plans[1].abi = 0;
		act("apply1");
	}
#endif
	return KERN_SUCCESS;
}

static kern_return_t
user_stop(kmod_info_t *ki, void *data)
{
	int stay = 0;

	(void)ki;
	(void)data;
	for (int n = 0; n < 2; n++) {
		if (held[n] == NULL)
			continue;
		act(n ? "restore1" : "restore0");
		stay |= held[n] != NULL;
	}
	if (stay)
		return KERN_FAILURE;
	sysctl_unregister_oid(&sysctl__debug_recaulk_kpatch_user);
	return KERN_SUCCESS;
}

extern kern_return_t _start(kmod_info_t *ki, void *data);
extern kern_return_t _stop(kmod_info_t *ki, void *data);
__attribute__((visibility("default"))) KMOD_EXPLICIT_DECL(dev.mavergreen.recaulk.test.kpatch-user, RECAULK_KPI_VERSION, _start, _stop)
__private_extern__ kmod_start_func_t *_realmain = user_start;
__private_extern__ kmod_stop_func_t *_antimain = user_stop;
__private_extern__ int _kext_apple_cc = __APPLE_CC__;
