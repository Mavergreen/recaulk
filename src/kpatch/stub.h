/* spec: docs/kernel-patch-library.md -- the entry stubs a hooked site is pointed at. Resident code of the library's that
   counts who is inside a handler, so that a kext can take its handler away and know when the last thread is out */
#ifndef RECAULK_KPATCH_STUB_H
#define RECAULK_KPATCH_STUB_H
#include "kpatch.h"

#define KP_MAX_STUBS 32
/* a line each, so that hot counts do not share one. A stub belongs for good to one site, original and flags */
struct kp_stub {
	volatile uint64_t count;		/* threads between counting in and counting out */
	kp_handler_t volatile handler;		/* NULL: every thread passes */
	uint64_t original;
	uint64_t site;
	uint32_t flags;
} __attribute__((aligned(64)));
extern struct kp_stub kp_stubs[KP_MAX_STUBS] __attribute__((visibility("hidden")));

/* what an answer to leave is held to; set before any stub is armed at a KP_ORIGINAL_NEVER_RETURNS site */
struct kp_leave_env {
	uint64_t text, text_size;		/* the kernel's: where leave_to may be */
	uint64_t exception_return;		/* thread_exception_return, which never returns */
};
extern struct kp_leave_env kp_leave_env __attribute__((visibility("hidden")));

/* The caller of these holds the library's lock. */
/* *i is a stub for that site: the one it had, when that is cleared and quiet, else a fresh one. ENOSPC when none is left. */
int kp_stub_get(uint64_t site, uint64_t original, uint32_t flags, unsigned *i);
uint64_t kp_stub_entry(unsigned i);		/* the address to point the site at */
void kp_stub_arm(unsigned i, kp_handler_t h);
void kp_stub_clear(unsigned i);			/* returns with the NULL seen by every later count */
int kp_stub_quiet(unsigned i);			/* cleared before: 1 once no thread is, or ever will be, in the old handler */
#endif
