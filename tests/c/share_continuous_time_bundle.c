/* A Recaulk copy built as a bundle linking librecaulk.a: it exports the continuous clocks its own copy carries as
 * ct_*, so the host can read them from two copies side by side.
 *
 * Built with -DSKEW_TOD, the copy's time of day runs a day ahead: the bundle defines gettimeofday itself, hidden, so
 * the static link binds every gettimeofday call in this image to it, Recaulk's members' included, and nothing outside
 * the image sees it. A copy that measured its own sleep offset from the time of day, as MacPorts' does, measures a
 * day of sleep the machine never had; a copy loaded after the machine really slept measures the same way. */
#include <dlfcn.h>
#include <errno.h>
#include <mach/mach_time.h>
#include <stdint.h>
#include <sys/time.h>
#include <time.h>

#define EXPORT __attribute__((visibility("default")))

uint64_t mach_continuous_time(void);
uint64_t mach_continuous_approximate_time(void);

#ifdef FAIL_TOD
/* Built with -DFAIL_TOD, the copy's time of day fails, as a transient failure would make its measurement give up; the
 * first failing call first runs the host's hook, which has another copy measure and publish in the meantime. */
static uint64_t (*hook)(void);
EXPORT void ct_set_hook(uint64_t (*f)(void)) { hook = f; }
__attribute__((visibility("hidden"))) int gettimeofday(struct timeval *restrict tv, void *restrict tz) {
    (void)tv;
    (void)tz;
    uint64_t (*f)(void) = hook;
    hook = 0;
    if (f) (void)f();
    errno = EIO;
    return -1;
}
#endif

#ifdef SKEW_TOD
__attribute__((visibility("hidden"))) int gettimeofday(struct timeval *restrict tv, void *restrict tz) {
    static int (*real)(struct timeval *restrict, void *restrict);
    if (!real) {
        void *sys = dlopen("/usr/lib/libSystem.B.dylib", RTLD_LAZY | RTLD_NOLOAD);
        real = (int (*)(struct timeval *restrict, void *restrict))dlsym(sys, "gettimeofday");
    }
    int rc = real(tv, tz);
    if (!rc && tv) tv->tv_sec += 86400;
    return rc;
}
#endif

EXPORT uint64_t ct_mct(void) { return mach_continuous_time(); }
EXPORT uint64_t ct_mcat(void) { return mach_continuous_approximate_time(); }
EXPORT int ct_gettime(clockid_t clk, struct timespec *ts) { return clock_gettime(clk, ts); }
EXPORT uint64_t ct_nsec(clockid_t clk) { return clock_gettime_nsec_np(clk); }
EXPORT int ct_tod(struct timeval *tv) { return gettimeofday(tv, NULL); }
