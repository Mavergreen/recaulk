/* spec: tests/guest/kpatch-boot.sh -- dev.mavergreen.recaulk.test.kpatch-probe depends on RecaulkPatch.kext and, when it
   starts, asks it for three kernel symbols, and counts the CPUs that arrive in one mp_rendezvous. It writes nothing to
   the kernel. The sysctl debug.recaulk_kpatch_probe holds the answers as name=value words. Never loaded outside a 10.9
   test. */
#include <mach/mach_types.h>
#include <mach/kmod.h>
#include <sys/types.h>
#include <sys/sysctl.h>
#include <kern/clock.h>
#include "kpatch.h"

extern int printf(const char *, ...);
extern int snprintf(char *, size_t, const char *, ...);
/* platform: com.apple.kpi.unsupported exports both (xnu-2422.115.4 osfmk/i386/mp.c, mp_desc.c) */
extern void mp_rendezvous(void (*setup)(void *), void (*action)(void *), void (*teardown)(void *), void *arg);
extern unsigned int real_ncpus;

static char answers[512];
SYSCTL_STRING(_debug, OID_AUTO, recaulk_kpatch_probe, CTLFLAG_RD | CTLFLAG_LOCKED, answers, sizeof answers, "");

static void
arrive(void *arg)
{
	__atomic_fetch_add((unsigned *)arg, 1, __ATOMIC_SEQ_CST);
}

static kern_return_t
probe_start(kmod_info_t *ki, void *data)
{
	static const char *const names[3] = { "_kqueue_scan", "_thread_terminate_self", "_execsw" };
	uint64_t live[3], now, ns;
	struct kp_kernel k;
	char why[96] = "";
	unsigned found = 0, arrived = 0;
	int err;

	(void)ki;
	(void)data;
	clock_get_uptime(&now);
	absolutetime_to_nanoseconds(now, &ns);
	err = kp_resolve(names, live, 3, &k, why, sizeof why);
	for (int i = 0; i < 3; i++)
		found += live[i] != 0;
	mp_rendezvous(arrive, NULL, NULL, &arrived);
	snprintf(answers, sizeof answers, "err=%d found=%u arrived=%u real_ncpus=%u seconds=%llu slide=0x%llx text=0x%llx "
	    "data=0x%llx data_size=0x%llx execsw=0x%llx why=%s", err, found, arrived, real_ncpus,
	    (unsigned long long)(ns / 1000000000ull), (unsigned long long)k.slide, (unsigned long long)k.text,
	    (unsigned long long)k.data, (unsigned long long)k.data_size, (unsigned long long)live[2], why);
	sysctl_register_oid(&sysctl__debug_recaulk_kpatch_probe);
	printf("RecaulkPatchProbe: %s\n", answers);
	return KERN_SUCCESS;
}

static kern_return_t
probe_stop(kmod_info_t *ki, void *data)
{
	(void)ki;
	(void)data;
	sysctl_unregister_oid(&sysctl__debug_recaulk_kpatch_probe);
	return KERN_SUCCESS;
}

extern kern_return_t _start(kmod_info_t *ki, void *data);
extern kern_return_t _stop(kmod_info_t *ki, void *data);
__attribute__((visibility("default"))) KMOD_EXPLICIT_DECL(dev.mavergreen.recaulk.test.kpatch-probe, RECAULK_KPI_VERSION, _start, _stop)
__private_extern__ kmod_start_func_t *_realmain = probe_start;
__private_extern__ kmod_stop_func_t *_antimain = probe_stop;
__private_extern__ int _kext_apple_cc = __APPLE_CC__;
