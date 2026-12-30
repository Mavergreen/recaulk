/* spec: tests/kpatch-runtime-test.sh -- dev.mavergreen.recaulk.test.kpatch-user is a product that patches the kernel through
   RecaulkPatch.kext and unloads again. Writing a word to the sysctl debug.recaulk_kpatch_user does one thing; reading it
   gives the last answer and the kernel's bytes now, as name=value words. Never loaded outside a disposable 10.9 guest.
   Built with USER_FAIL_START, its start fails before it applies anything; with USER_FAIL_AFTER, it breaks the library's
   rule and fails after; with USER_APPLY_AT_START, it applies one plan and then a bad one; USER_LEAVE replaces the plans'
   way to leave.
   Plan 2 hooks three places and passes everything on; for the process whose number was written after "return" or "hold", its
   socketpair(2) fails with ENOBUFS, or waits until "go". Plan 3 hooks the first of them as a site whose original never
   returns; for the process after "leave", socketpair(2) ends it with status 7. */
#include <mach/mach_types.h>
#include <mach/kmod.h>
#include <sys/types.h>
#include <sys/errno.h>
#include <sys/param.h>
#include <sys/proc.h>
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

/* ---- hooks ---- */
enum { PASS, RETURN, HOLD, LEAVE };
static volatile int mode, marked;
static volatile uint64_t pairs, fats, scripts;
static uint64_t exit1_at;

static void
on_pair(struct kp_call *c)
{
	int m = mode;
	__atomic_fetch_add(&pairs, 1, __ATOMIC_SEQ_CST);
	if (m == PASS || proc_selfpid() != marked)
		return;
	if (m == RETURN) {
		c->answer = KP_RETURN;
		c->value = ENOBUFS;
	} else if (m == HOLD) {
		/* a minute at most, so that a test that dies leaves nobody here */
		struct timespec ts = { 0, 100 * 1000 * 1000 };
		for (int i = 0; i < 600 && mode == HOLD; i++)
			msleep((void *)(uintptr_t)&mode, NULL, PWAIT, "kphold", &ts);
	} else if (m == LEAVE) {
		/* exit1(p, W_EXITCODE(7, 0), retval), as exit(2) does; retval is only for a vfork child */
		c->answer = KP_LEAVE;
		c->leave_to = exit1_at;
		c->leave_arg[0] = (uint64_t)(uintptr_t)current_proc();
		c->leave_arg[1] = 7 << 8;
	}
}
static void on_fat(struct kp_call *c) { (void)c; __atomic_fetch_add(&fats, 1, __ATOMIC_SEQ_CST); }
static void on_script(struct kp_call *c) { (void)c; __atomic_fetch_add(&scripts, 1, __ATOMIC_SEQ_CST); }

static uint8_t pair_old[] = { PAIR_OLD };
static uint64_t fat_old, script_old;
static struct kp_site hooks[3] = {
	{ .kind = KP_HOOK_CALL, .span = KP_ONE_INSN, .name = "pair", .expect = pair_old, .len = sizeof pair_old, .write_off = PAIR_OFF,
	    .write_len = 4, .handler = on_pair },
	{ .kind = KP_HOOK_PTR, .span = KP_POINTER, .name = "fat", .expect = (const uint8_t *)&fat_old, .len = 8, .write_len = 8,
	    .handler = on_fat },
	{ .kind = KP_HOOK_PTR, .span = KP_POINTER, .name = "script", .expect = (const uint8_t *)&script_old, .len = 8,
	    .write_len = 8, .handler = on_script },
};
/* the original does return here; saying it does not is what lets the handler answer KP_LEAVE */
static struct kp_site leaves[1];

static struct kp_plan plans[4] = {
	{ .abi = KP_ABI, .leave = USER_LEAVE, .owner = "kpatch-user", .name = "attach", .uuid = { UUID_13F1911 },
	    .sites = attach, .nsites = 1 },
	{ .abi = KP_ABI, .leave = USER_LEAVE, .owner = "kpatch-user", .name = "restart", .uuid = { UUID_13F1911 },
	    .sites = restart, .nsites = 2 },
	{ .abi = KP_ABI, .leave = KP_LEAVE_STUBS, .owner = "kpatch-user", .name = "hooks", .uuid = { UUID_13F1911 },
	    .sites = hooks, .nsites = 3 },
	{ .abi = KP_ABI, .leave = KP_LEAVE_STUBS, .owner = "kpatch-user", .name = "leaves", .uuid = { UUID_13F1911 },
	    .sites = leaves, .nsites = 1 },
};
static struct kp_handle *held[4];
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

/* WORDn: 1 and n when word is WORD and a number */
static int
is(const char *word, const char *w, int *n)
{
	size_t l = strlen(w);
	if (strncmp(word, w, l) != 0 || word[l] == '\0')
		return 0;
	*n = 0;
	for (word += l; *word >= '0' && *word <= '9' && *n < 1000000; word++)
		*n = *n * 10 + (*word - '0');
	return *word == '\0';
}

static int
act(const char *word)
{
	int n;
	if (is(word, "apply", &n) && n < 4) {
		struct kp_handle *h;
		last_err = kp_apply(&plans[n], &h, &last);
		if (last_err == 0)
			held[n] = h;
	} else if (is(word, "restore", &n) && n < 4) {
		last_err = kp_restore(held[n], &last);
		if (last_err == 0)
			held[n] = NULL;
	} else if (strcmp(word, "flip") == 0) {
		flip();
	} else if (strcmp(word, "go") == 0) {
		mode = PASS;
		wakeup((void *)(uintptr_t)&mode);
	} else if (is(word, "return", &n)) {
		marked = n;
		mode = RETURN;
	} else if (is(word, "hold", &n)) {
		marked = n;
		mode = HOLD;
	} else if (is(word, "leave", &n)) {
		marked = n;
		mode = LEAVE;
	} else {
		return EINVAL;
	}
	return 0;
}

static int
user_sysctl SYSCTL_HANDLER_ARGS
{
	const uint8_t *a = (const uint8_t *)(uintptr_t)(attach[0].addr + ATTACH_OFF);
	const uint8_t *c = (const uint8_t *)(uintptr_t)(restart[0].addr + CALL_OFF);
	const uint8_t *r = (const uint8_t *)(uintptr_t)(restart[1].addr + RESULT_OFF);
	const uint64_t *x = (const uint64_t *)(uintptr_t)hooks[1].addr;
	char buf[320];
	int err;

	(void)arg1;
	(void)arg2;
	snprintf(buf, sizeof buf, "err=%d state=%u site=%u attach=%02x call=%02x%02x%02x%02x result=%02x%02x%02x hooked=%d pairs=%llu fats=%llu scripts=%llu "
	    "why=%s", last_err,
	    last.state, last.site, a[0], c[0], c[1], c[2], c[3], r[0], r[1], r[2],
	    memcmp((const void *)(uintptr_t)hooks[0].addr, pair_old, sizeof pair_old) != 0 && x[0] != fat_old && x[2] != script_old,
	    (unsigned long long)pairs, (unsigned long long)fats, (unsigned long long)scripts, last.why);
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
	static const char *const names[6] = { "_kevent_register", "_kqueue_scan", "_socketpair", "_socreate",
		"_execsw", "_exit1" };
	uint64_t live[6];
	int32_t disp;
	struct kp_kernel k;
	char why[96] = "";

	(void)ki;
	(void)data;
	if (kp_resolve(names, live, 6, &k, why, sizeof why) != 0) {
		printf("RecaulkPatchUser: %s\n", why);
		return KERN_FAILURE;
	}
	attach[0].addr = live[0] + ATTACH_FROM_KEVENT_REGISTER;
	restart[0].addr = live[1] + CALL_FROM_KQUEUE_SCAN;
	restart[1].addr = live[1] + RESULT_FROM_KQUEUE_SCAN;
	hooks[0].addr = live[2] + PAIR_FROM_SOCKETPAIR;
	hooks[0].original = live[3];
	disp = (int32_t)(live[3] - (hooks[0].addr + PAIR_OFF + 4));
	memcpy(pair_old + PAIR_OFF, &disp, 4);
	leaves[0] = hooks[0];
	leaves[0].flags = KP_ORIGINAL_NEVER_RETURNS;
	hooks[1].addr = live[4] + EXECSW_FAT;
	hooks[2].addr = live[4] + EXECSW_SCRIPT;
	/* the two functions have no names of their own to ask for: whatever is there now, which the library checks is kernel text */
	hooks[1].original = fat_old = *(const uint64_t *)(uintptr_t)hooks[1].addr;
	hooks[2].original = script_old = *(const uint64_t *)(uintptr_t)hooks[2].addr;
	exit1_at = live[5];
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
	for (int n = 0; n < 4; n++) {
		if (held[n] == NULL)
			continue;
		last_err = kp_restore(held[n], &last);
		if (last_err == 0)
			held[n] = NULL;
		else
			stay = 1;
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
