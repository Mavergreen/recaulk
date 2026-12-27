/* spec: docs/kernel-patch-library.md -- RecaulkPatch.kext's interface: the only header a kext that uses it includes.
   Name dev.mavergreen.recaulk.patch in OSBundleLibraries. Thread context only, interrupts on, no spin lock held. */
#ifndef RECAULK_KPATCH_H
#define RECAULK_KPATCH_H
#include <sys/types.h>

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
   with every live[i] 0 and the reason in why: ESRCH when a name is not in the kernel, EINVAL for more than KP_MAX_NAMES,
   or for a name that is NULL or empty.
   It reads /mach_kernel, on a kernel thread of its own, and waits for that. */
int kp_resolve(const char *const *names, uint64_t *live, size_t n, struct kp_kernel *k, char *why, size_t whylen);
#endif
