/* spec: docs/kernel-patch-library.md -- the kext's identity, start and stop. It does nothing until another kext calls
   it, and starts only on Darwin 13 (10.9). */
#include <mach/mach_types.h>
#include <mach/kmod.h>
#include <libkern/version.h>
#include "../kext/core.h"
#include "kpatch_kext.h"

extern int printf(const char *, ...);

static kern_return_t
kp_kmod_start(kmod_info_t *ki, void *data)
{
	(void)ki;
	(void)data;
	if (!rk_kernel_supported(version_major)) {
		printf(KP_LOG "not starting: this kernel is Darwin %d, not 13 (10.9)\n", version_major);
		return KERN_FAILURE;
	}
	if (kp_start() != 0) {
		printf(KP_LOG "not starting: cannot allocate its locks\n");
		return KERN_FAILURE;
	}
	printf(KP_LOG "started " RECAULK_KPI_VERSION "\n");
	return KERN_SUCCESS;
}

static kern_return_t
kp_kmod_stop(kmod_info_t *ki, void *data)
{
	(void)ki;
	(void)data;
	/* a kext that went away without restoring its plan leaves the record of what the kernel holds; keep it until restart */
	if (kp_stop() != 0) {
		printf(KP_LOG "not stopping: a plan is applied, or a hook was, so the kernel may still come here\n");
		return KERN_FAILURE;
	}
	return KERN_SUCCESS;
}

/* platform: libkmod.a's _start and _stop call _realmain and _antimain; kxld finds _kmod_info by name */
extern kern_return_t _start(kmod_info_t *ki, void *data);
extern kern_return_t _stop(kmod_info_t *ki, void *data);
__attribute__((visibility("default"))) KMOD_EXPLICIT_DECL(dev.mavergreen.recaulk.patch, RECAULK_KPI_VERSION, _start, _stop)
__private_extern__ kmod_start_func_t *_realmain = kp_kmod_start;
__private_extern__ kmod_stop_func_t *_antimain = kp_kmod_stop;
__private_extern__ int _kext_apple_cc = __APPLE_CC__;
