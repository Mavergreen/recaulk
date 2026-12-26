// spec: verify.py "THE LOG FORMAT", MS -- the clock that every process of the guest shares, in ms
#ifndef NODE_PROBES_CLOCK_H
#define NODE_PROBES_CLOCK_H
#include <mach/mach_time.h>

static inline double probe_now(void) {
    static mach_timebase_info_data_t base;
    if (!base.denom) mach_timebase_info(&base);
    return (double)mach_absolute_time() * base.numer / base.denom / 1e6;
}
#endif
