/* spec: docs/kernel-patch-library.md -- what kmod.c and kpatch.c share; all of it stays private */
#ifndef RECAULK_KPATCH_KEXT_H
#define RECAULK_KPATCH_KEXT_H
#define KP_LOG "RecaulkPatch: "
int kp_start(void);	/* 0, or ENOMEM */
int kp_stop(void);	/* 0; or EBUSY while any plan is applied, or once any hook was, and then nothing is freed */
#endif
