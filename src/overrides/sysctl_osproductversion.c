/*
 * sysctlbyname, public, for libRecaulkSystem.dylib -- Recaulk's own: kern.osproductversion is the macOS version.
 * README.md "OS version".
 *
 * platform: measured on 10.9.5 (xnu-2422.115.15), sysctlbyname("kern.osproductversion") fails with ENOENT; which
 * release's kernel first has it is UNVERIFIED. A program built against a later SDK asks for it to name
 * the macOS it runs on: Bun's crash report then reads "macOS v" with no version. So on 10.9's kernel (below xnu-2782) that
 * name answers 10.9.5, the floor Recaulk installs on, unasked, as src/backfills/os_version.c does: a sysctl inside a
 * (deny default) sandbox starts sandboxd (src/xnu_version.h). It answers as 10.9's kernel answers its own read-only
 * strings, measured on 10.9.5 with kern.osrelease: a size query gets the length with its NUL; a buffer too short
 * gets nothing, a length of 0 and success; a write is EPERM; a buffer with no length is ENOMEM; a call with neither
 * succeeds. Every other name, and every name on a later kernel, is the system's,
 * so a later kernel without the name still fails as before.
 *
 * Only sysctlbyname: sysctlnametomib and sysctl() still do not know the name. librecaulk.a has no copy: this needs a
 * constructor (below), which tests/rule-backfills-add-only.sh keeps out of librecaulk.a.
 */
#include <dlfcn.h>
#include <errno.h>
#include <stddef.h>
#include <string.h>
#include "../xnu_version.h"

typedef int sysctlbyname_fn(const char *, void *, size_t *, void *, size_t);

static sysctlbyname_fn *system_sysctlbyname;

static sysctlbyname_fn *find_system(void) {
    sysctlbyname_fn *f = __atomic_load_n(&system_sysctlbyname, __ATOMIC_ACQUIRE);
    if (!f) {
        f = (sysctlbyname_fn *)dlsym(RTLD_NEXT, "sysctlbyname");
        __atomic_store_n(&system_sysctlbyname, f, __ATOMIC_RELEASE);
    }
    return f;
}

/* platform: an allocator may ask sysctlbyname while it holds its own lock, and dlsym takes dyld's, which a thread
 * in dlopen holds while it allocates: so the system's is found as the dylib loads, not on that first call */
__attribute__((constructor)) static void find_system_early(void) { (void)find_system(); }

static const char version[] = "10.9.5";

int recaulk_export_sysctlbyname(const char *, void *, size_t *, void *, size_t) __asm("_sysctlbyname");
int recaulk_export_sysctlbyname(const char *name, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    if (name && strcmp(name, "kern.osproductversion") == 0) {
        int xnu = recaulk_xnu_major();
        if (xnu > 0 && xnu < 2782) {
            if (newp) { errno = EPERM; return -1; }
            if (!oldlenp) {
                if (!oldp) return 0;
                errno = ENOMEM;
                return -1;
            }
            if (!oldp) { *oldlenp = sizeof version; return 0; }
            if (*oldlenp < sizeof version) { *oldlenp = 0; return 0; }
            memcpy(oldp, version, sizeof version);
            *oldlenp = sizeof version;
            return 0;
        }
    }
    return find_system()(name, oldp, oldlenp, newp, newlen);
}
