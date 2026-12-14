/*
 * mach_continuous_time and mach_continuous_approximate_time (macOS 10.12) for 10.9, with the clock_gettime and
 * clock_gettime_nsec_np clocks built on them, read from one sleep offset per process.
 *
 * spec: vendor/macports-legacy-support/src/time.c -- continuous time is mach_absolute_time plus a sleep offset: the
 * time since boot (time of day less kern.boottime) less mach_absolute_time, taken as zero unless it exceeds 5 s or
 * 100 ppm of the uptime, whichever is larger. MacPorts measures it in each copy as the copy loads and keeps it in that
 * copy's statics, so a copy loaded after the machine slept (a dlopened bundle with its own librecaulk.a, or
 * libRecaulkSystem.dylib beside a static copy) adds a different offset and reports a different continuous time. Here
 * the offset is measured as MacPorts measures it, once per process, by whichever copy asks first, and every copy
 * reads that one.
 *
 * spec: share.h -- the offset lives in a block every Recaulk copy in the process shares (RECAULK_SHARE_CONTINUOUS_TIME,
 * version 1). It is one word, the offset plus one, 0 until measured: the first measurement to land is published
 * with a compare-and-swap, so racing first calls agree, and no lock is held, so a fork never leaves one locked. A
 * measurement that failed for a transient reason (a sysctl or gettimeofday error) answers with no offset and is
 * tried again on the next call, as MacPorts does; one whose boot time is garbage is published as zero.
 *
 * spec: build/macports-wrapped.txt -- MacPorts' own mach_continuous_time, mach_continuous_approximate_time,
 * clock_gettime and clock_gettime_nsec_np are renamed ___recaulk_mp_<name> in mp-time.o; these define the public
 * names, answer CLOCK_MONOTONIC (quantized to microseconds, as MacPorts'), CLOCK_MONOTONIC_RAW and
 * CLOCK_MONOTONIC_RAW_APPROX from the shared offset, and hand every other clock to MacPorts'. On a macOS that has
 * these (10.12 on), the forwarding layer calls the system's, and none of this runs.
 *
 * A copy of a release before this one keeps MacPorts' per-copy offset, as before.
 */
#include <errno.h>
#include <mach/mach_time.h>
#include <stdint.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <time.h>

#include "share.h"

int __recaulk_mp_clock_gettime(clockid_t clk_id, struct timespec *ts) __asm__("___recaulk_mp_clock_gettime");
uint64_t __recaulk_mp_clock_gettime_nsec_np(clockid_t clk_id) __asm__("___recaulk_mp_clock_gettime_nsec_np");

/* Frozen at (RECAULK_SHARE_CONTINUOUS_TIME, 1): the sleep offset in mach units plus one, 0 while unmeasured. */
struct ct_block {
    uint64_t offset_plus1;
};

RECAULK_SHARE_DEFINE(RECAULK_SHARE_CONTINUOUS_TIME, 1, struct ct_block, g_ct) = { 0 };

/* a cache of the mach timebase, a system fact; numer 0 until read */
static mach_timebase_info_data_t timebase;

static int get_timebase(void) {
    mach_timebase_info_data_t tb;
    if (__atomic_load_n(&timebase.numer, __ATOMIC_ACQUIRE)) return 0;
    if (mach_timebase_info(&tb) != KERN_SUCCESS || !tb.numer || !tb.denom) return -1;
    timebase.denom = tb.denom;
    __atomic_store_n(&timebase.numer, tb.numer, __ATOMIC_RELEASE);
    return 0;
}

/* spec: vendor/macports-legacy-support/src/time.c tvdiff2mach -- a timeval difference in mach units, in floating
 * point, the 32-bit tv_sec case aside (Recaulk builds x86_64 only) */
static int64_t tvdiff2mach(const struct timeval *tv1, const struct timeval *tv2) {
    double d = (double)(tv1->tv_sec - tv2->tv_sec) * 1E9 + (tv1->tv_usec - tv2->tv_usec) * 1000.0;
    return (int64_t)(d * timebase.denom / timebase.numer);
}

enum { MEASURED, RETRY, GARBAGE };

static int get_boottime(struct timeval *bt) {
    int mib[] = { CTL_KERN, KERN_BOOTTIME };
    size_t len = sizeof *bt;
    if (sysctl(mib, 2, bt, &len, NULL, 0)) return RETRY;
    return len == sizeof *bt ? MEASURED : GARBAGE;
}

struct todmach {
    struct timeval tod;
    uint64_t before, after, diff;
};

/* spec: vendor/macports-legacy-support/src/time.c get_todmach -- the time of day at its next change, between two
 * mach_absolute_time reads */
static int get_todmach(struct todmach *s) {
    struct timeval tv1, tv2;
    uint64_t mt1, mt2;
    if (gettimeofday(&tv1, NULL)) return -1;
    mt2 = mach_absolute_time();
    do {
        mt1 = mt2;
        if (gettimeofday(&tv2, NULL)) return -1;
        mt2 = mach_absolute_time();
    } while (tv2.tv_usec == tv1.tv_usec);
    s->tod = tv2;
    s->before = mt1;
    s->after = mt2;
    s->diff = (mt2 - mt1 + 1 + 2) / 2;
    return 0;
}

/* spec: vendor/macports-legacy-support/src/time.c get_sleepofs_info and get_sleep_offset -- the tightest of five
 * time-of-day samples, taken while kern.boottime holds still; the offset, zero unless it exceeds 5 s or 100 ppm of
 * the uptime (MacPorts' MIN_SLEEP_OFFSET_ADVANCE and MAX_DRIFT_PPM against a first offset of zero, a negative raw
 * offset its baseline) */
static int measure(uint64_t *offset) {
    static const struct timeval five = { 5, 0 }, zero = { 0, 0 };
    struct timeval bt, bt2;
    struct todmach best, s;
    int rc;
    if (get_timebase()) return RETRY;
    if ((rc = get_boottime(&bt)) != MEASURED) return rc;
    for (;;) {
        if (get_todmach(&best)) return RETRY;
        for (int tries = 1; tries < 5; tries++) {
            if (get_todmach(&s)) return RETRY;
            if (s.diff < best.diff) best = s;
        }
        if ((rc = get_boottime(&bt2)) != MEASURED) return rc;
        if (bt2.tv_sec == bt.tv_sec && bt2.tv_usec == bt.tv_usec) break;
        bt = bt2;
    }
    int64_t since_boot = tvdiff2mach(&best.tod, &bt);
    if (since_boot < 0) return GARBAGE;
    int64_t raw = since_boot - (int64_t)((best.before + best.after) / 2);
    int64_t least = tvdiff2mach(&five, &zero), drift = (int64_t)(best.before / (1000000 / 100));
    if (drift > least) least = drift;
    *offset = raw > least ? (uint64_t)raw : 0;
    return MEASURED;
}

/* The process's sleep offset, measured by the first copy to ask. */
static uint64_t sleep_offset(void) {
    struct ct_block *b = g_ct_shared();
    uint64_t seen = __atomic_load_n(&b->offset_plus1, __ATOMIC_ACQUIRE), offset = 0;
    if (seen) return seen - 1;
    switch (measure(&offset)) {
    case RETRY:
        /* this measurement failed for now; another copy may have published since the first look */
        seen = __atomic_load_n(&b->offset_plus1, __ATOMIC_ACQUIRE);
        return seen ? seen - 1 : 0;
    case GARBAGE: offset = 0; break;
    default: break;
    }
    if (__atomic_compare_exchange_n(&b->offset_plus1, &seen, offset + 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE))
        return offset;
    return seen - 1;
}

static uint64_t continuous(void) {
    uint64_t offset = sleep_offset();
    return mach_absolute_time() + offset;
}

static uint64_t continuous_approximate(void) {
    uint64_t offset = sleep_offset();
    return mach_approximate_time() + offset;
}

uint64_t mach_continuous_time(void) {
    return continuous();
}

uint64_t mach_continuous_approximate_time(void) {
    return continuous_approximate();
}

/* mach units in ns, exact for the 1/1 timebase every x86_64 Mac has, as MacPorts' mach2nanos is; 0 when the
 * timebase cannot be read, as MacPorts' */
static uint64_t nanos(uint64_t mach) {
    if (!timebase.numer) return 0;
    if (timebase.numer == timebase.denom) return mach;
    return (uint64_t)((unsigned __int128)mach * timebase.numer / timebase.denom);
}

/* The continuous clock clk_id names, in ns; *handled 0 when clk_id is none of them, *err -1 when the timebase cannot
 * be read (the clock then reads 0, as MacPorts' does) */
static uint64_t continuous_clock(clockid_t clk_id, int *handled, int *err) {
    *handled = 1;
    *err = get_timebase();
    switch (clk_id) {
    case CLOCK_MONOTONIC: return nanos(continuous()) / 1000 * 1000;
    case CLOCK_MONOTONIC_RAW: return nanos(continuous());
    case CLOCK_MONOTONIC_RAW_APPROX: return nanos(continuous_approximate());
    default: *handled = 0; return 0;
    }
}

uint64_t clock_gettime_nsec_np(clockid_t clk_id) {
    int handled, err;
    uint64_t ns = continuous_clock(clk_id, &handled, &err);
    return handled ? ns : __recaulk_mp_clock_gettime_nsec_np(clk_id);
}

int clock_gettime(clockid_t clk_id, struct timespec *ts) {
    int handled, err;
    uint64_t ns = continuous_clock(clk_id, &handled, &err);
    if (!handled) return __recaulk_mp_clock_gettime(clk_id, ts);
    ts->tv_sec = (time_t)(ns / 1000000000U);
    ts->tv_nsec = (long)(ns % 1000000000U);
    return err ? -1 : 0;
}
