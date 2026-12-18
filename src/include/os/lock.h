#include <os/_recaulk_macports_lock.h>
#ifndef RECAULK_OS_LOCK_H
#define RECAULK_OS_LOCK_H
/* spec: README.md "Declarations" -- supply the assertion only alongside the MacPorts lock. */
#if __MPLS_SDK_SUPPORT_OS_UNFAIR_LOCK__
#include <sys/cdefs.h>
__BEGIN_DECLS
void os_unfair_lock_assert_owner(os_unfair_lock_t lock);
__END_DECLS
#endif
#endif
