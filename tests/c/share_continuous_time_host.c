/* Loads two Recaulk copies as bundles with dlopen(RTLD_LOCAL), as Python loads extension modules, and checks that
 * they report one continuous time. A is an ordinary copy; B's time of day runs a day ahead (share_continuous_time_bundle.c
 * SKEW_TOD), as a copy measuring the sleep offset for itself would see it after a day's sleep. A reads the clock
 * before B loads, so A's is the process's measurement. Links no Recaulk itself.
 *   share_continuous_time_host agree A B       both copies' mach_continuous_time and its approximate twin agree
 *   share_continuous_time_host monotonic A B   1e5 reads, alternating copies, never step back
 *   share_continuous_time_host clocks A B      each copy's continuous clock_gettime and clock_gettime_nsec_np agree
 *                                              with mach_continuous_time in ns; the other clocks still answer
 *   share_continuous_time_host retry B C       C's measurement fails (share_continuous_time_bundle.c FAIL_TOD) after B,
 *                                              a day ahead, has published: C reports B's time, not a zero offset */
#include <dlfcn.h>
#include <errno.h>
#include <mach/mach_time.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

struct copy {
    uint64_t (*mct)(void);
    uint64_t (*mcat)(void);
    int (*gettime)(clockid_t, struct timespec *);
    uint64_t (*nsec)(clockid_t);
    int (*tod)(struct timeval *);
};

static int failures;
#define CHECK(cond) do { if (!(cond)) { printf("FAIL line %d: %s\n", __LINE__, #cond); failures++; } } while (0)

/* The skew a sandwich of three reads may show: call skew between neighbouring reads, generous for a loaded machine.
 * A copy that measured its own offset is a day off. */
#define SKEW_NS 2000000ULL

static struct copy load(const char *path) {
    struct copy c;
    void *h = dlopen(path, RTLD_LOCAL | RTLD_NOW);
    if (!h) { printf("FAIL: dlopen %s: %s\n", path, dlerror()); exit(1); }
    c.mct = (uint64_t (*)(void))dlsym(h, "ct_mct");
    c.mcat = (uint64_t (*)(void))dlsym(h, "ct_mcat");
    c.gettime = (int (*)(clockid_t, struct timespec *))dlsym(h, "ct_gettime");
    c.nsec = (uint64_t (*)(clockid_t))dlsym(h, "ct_nsec");
    c.tod = (int (*)(struct timeval *))dlsym(h, "ct_tod");
    if (!c.mct || !c.mcat || !c.gettime || !c.nsec || !c.tod) { printf("FAIL: %s lacks ct_*\n", path); exit(1); }
    return c;
}

static mach_timebase_info_data_t tb;
static uint64_t ns(uint64_t mach) { return (uint64_t)((unsigned __int128)mach * tb.numer / tb.denom); }
static uint64_t ts_ns(const struct timespec *ts) { return (uint64_t)ts->tv_sec * 1000000000ULL + (uint64_t)ts->tv_nsec; }

/* lo <= mid <= hi, and hi - lo within SKEW_NS: mid was read between lo and hi, on one clock */
static int between(const char *what, uint64_t lo, uint64_t mid, uint64_t hi) {
    if (lo <= mid && mid <= hi && hi - lo <= SKEW_NS) return 1;
    printf("FAIL: %s: %llu not between %llu and %llu (off by %lld ns from the first)\n", what,
           (unsigned long long)mid, (unsigned long long)lo, (unsigned long long)hi, (long long)(mid - lo));
    failures++;
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 4) { puts("usage: share_continuous_time_host CASE A B"); return 2; }
    const char *c = argv[1];
    alarm(30);
    if (mach_timebase_info(&tb) != KERN_SUCCESS || !tb.denom) { puts("FAIL: mach_timebase_info"); return 1; }
    if (!strcmp(c, "retry")) {
        struct copy b = load(argv[2]), f = load(argv[3]);
        void (*set_hook)(uint64_t (*)(void)) = (void (*)(uint64_t (*)(void)))dlsym(dlopen(argv[3], RTLD_LOCAL | RTLD_NOLOAD), "ct_set_hook");
        if (!set_hook) { puts("FAIL: C lacks ct_set_hook"); return 1; }
        set_hook(b.mct); /* B measures, a day ahead, while C's own measurement is failing */
        uint64_t t2 = f.mct();
        uint64_t t1 = b.mct(), t3 = b.mct();
        /* B published during C's read, so B's reads after it are no earlier than C's, and a day ahead of a zero offset */
        CHECK(t2 + SKEW_NS * tb.denom / tb.numer >= t1 && t2 <= t3);
        CHECK(t1 - mach_absolute_time() > 80000ULL * 1000000000ULL * tb.denom / tb.numer);
        if (!failures) printf("ok %s\n", c);
        return failures != 0;
    }
    struct copy a = load(argv[2]);
    (void)a.mct(); /* A's read comes first: the process's measurement, whatever B would measure */
    struct copy b = load(argv[3]);

    /* the injection is live: B's time of day is a day ahead of A's, so a copy measuring for itself is a day off */
    struct timeval ta, tb2;
    CHECK(a.tod(&ta) == 0 && b.tod(&tb2) == 0);
    if (tb2.tv_sec - ta.tv_sec < 86000) { printf("FAIL: B's time of day is not a day ahead (%ld s), so nothing is checked\n", (long)(tb2.tv_sec - ta.tv_sec)); failures++; }

    if (!strcmp(c, "agree")) {
        for (int i = 0; i < 100; i++) {
            uint64_t t1 = a.mct(), t2 = b.mct(), t3 = a.mct();
            if (!between("B's mach_continuous_time between two of A's", t1, t2, t3)) break;
            t1 = b.mct(); t2 = a.mct(); t3 = b.mct();
            if (!between("A's mach_continuous_time between two of B's", t1, t2, t3)) break;
            t1 = a.mcat(); t2 = b.mcat(); t3 = a.mcat();
            if (!between("B's mach_continuous_approximate_time between two of A's", t1, t2, t3)) break;
            t1 = a.mct(); t2 = b.mcat(); t3 = a.mct();
            if (!between("B's approximate time between two of A's mach_continuous_time", t1, t2, t3)) break;
        }
        /* continuous time includes sleep, so it is never behind the absolute clock */
        uint64_t abs = mach_absolute_time(), ct = a.mct();
        CHECK(ct >= abs);
    } else if (!strcmp(c, "monotonic")) {
        uint64_t prev = 0;
        for (int i = 0; i < 100000; i++) {
            uint64_t t = (i & 1) ? b.mct() : a.mct();
            if (t < prev) { printf("FAIL: read %d (%s) stepped back: %llu after %llu\n", i, (i & 1) ? "B" : "A", (unsigned long long)t, (unsigned long long)prev); failures++; break; }
            prev = t;
        }
    } else if (!strcmp(c, "clocks")) {
        struct copy cs[2] = { a, b };
        for (int k = 0; k < 2; k++) {
            struct copy x = cs[k], other = cs[!k];
            struct timespec ts;
            uint64_t lo, hi;
            char what[160];
            /* the continuous clocks, read from x, against the other copy's mach_continuous_time */
            lo = ns(other.mct()); CHECK(x.gettime(CLOCK_MONOTONIC_RAW, &ts) == 0); hi = ns(other.mct());
            snprintf(what, sizeof what, "copy %c clock_gettime(CLOCK_MONOTONIC_RAW)", "AB"[k]); between(what, lo, ts_ns(&ts), hi);
            lo = ns(other.mct()); CHECK(x.gettime(CLOCK_MONOTONIC_RAW_APPROX, &ts) == 0); hi = ns(other.mct());
            snprintf(what, sizeof what, "copy %c clock_gettime(CLOCK_MONOTONIC_RAW_APPROX)", "AB"[k]); between(what, lo, ts_ns(&ts), hi);
            /* CLOCK_MONOTONIC is quantized to microseconds, as MacPorts' is */
            lo = ns(other.mct()); CHECK(x.gettime(CLOCK_MONOTONIC, &ts) == 0); hi = ns(other.mct());
            CHECK(ts.tv_nsec % 1000 == 0);
            snprintf(what, sizeof what, "copy %c clock_gettime(CLOCK_MONOTONIC)", "AB"[k]); between(what, lo / 1000 * 1000, ts_ns(&ts), hi);
            uint64_t v;
            lo = ns(other.mct()); v = x.nsec(CLOCK_MONOTONIC_RAW); hi = ns(other.mct());
            snprintf(what, sizeof what, "copy %c clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)", "AB"[k]); between(what, lo, v, hi);
            lo = ns(other.mct()); v = x.nsec(CLOCK_MONOTONIC_RAW_APPROX); hi = ns(other.mct());
            snprintf(what, sizeof what, "copy %c clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW_APPROX)", "AB"[k]); between(what, lo, v, hi);
            lo = ns(other.mct()); v = x.nsec(CLOCK_MONOTONIC); hi = ns(other.mct());
            CHECK(v % 1000 == 0);
            snprintf(what, sizeof what, "copy %c clock_gettime_nsec_np(CLOCK_MONOTONIC)", "AB"[k]); between(what, lo / 1000 * 1000, v, hi);
            /* the clocks that never counted sleep still answer as before */
            lo = ns(mach_absolute_time()); CHECK(x.gettime(CLOCK_UPTIME_RAW, &ts) == 0); hi = ns(mach_absolute_time());
            snprintf(what, sizeof what, "copy %c clock_gettime(CLOCK_UPTIME_RAW)", "AB"[k]); between(what, lo, ts_ns(&ts), hi);
            lo = ns(mach_absolute_time()); v = x.nsec(CLOCK_UPTIME_RAW); hi = ns(mach_absolute_time());
            snprintf(what, sizeof what, "copy %c clock_gettime_nsec_np(CLOCK_UPTIME_RAW)", "AB"[k]); between(what, lo, v, hi);
            struct timeval tv;
            CHECK(x.tod(&tv) == 0);
            CHECK(x.gettime(CLOCK_REALTIME, &ts) == 0);
            CHECK(ts.tv_sec - tv.tv_sec <= 1 && ts.tv_sec >= tv.tv_sec);
            v = x.nsec(CLOCK_REALTIME);
            CHECK(v / 1000000000ULL - (uint64_t)tv.tv_sec <= 1);
            CHECK(x.gettime(CLOCK_PROCESS_CPUTIME_ID, &ts) == 0);
            CHECK(x.nsec(CLOCK_THREAD_CPUTIME_ID) != 0);
            errno = 0;
            CHECK(x.gettime((clockid_t)12345, &ts) == -1 && errno == EINVAL);
            errno = 0;
            CHECK(x.nsec((clockid_t)12345) == 0 && errno == EINVAL);
        }
    } else {
        printf("unknown case %s\n", c);
        return 2;
    }
    if (!failures) printf("ok %s\n", c);
    return failures != 0;
}
