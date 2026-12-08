/*
 * ulock.c -- MavericksLegacySupport libSystem shim.
 * Split verbatim from the former modern_api_polyfills.c; the shared DBG
 * helper and common includes live in mav_shim_debug.h.
 */
#include "mav_shim_debug.h"
#include "share.h"

/* ── ulock (10.12+) is a futex-like kernel primitive. 10.9's kernel lacks it.
 * Darwin's __ulock_wait returns -errno (negative int); Bun's Zig runtime
 * panics if it gets anything it doesn't recognize. Emulated below with a
 * mutex and condition variable per bucket of addresses; no polling. */
#include <sys/time.h>

#define UL_OPERATION_MASK           0x000000FF
#define UL_COMPARE_AND_WAIT         1
#define UL_COMPARE_AND_WAIT_SHARED  3
#define UL_COMPARE_AND_WAIT64       5

/* Condvar-based __ulock emulation. Each address hashes to one of ULOCK_BUCKETS buckets, a mutex and condition
 * pair. A waiter checks the user's atomic word inside its bucket's mutex and cond_waits while the value still
 * matches; __ulock_wake broadcasts the bucket of its address, and every waiter there re-checks its own (addr,
 * value) and either returns or waits again. A wait and a wake on one address always meet in one bucket, so the
 * herd a wake stirs is only the waiters whose addresses share its bucket. No polling, so idle CPU is truly zero.
 *
 * spec: share.h -- the buckets live in a block every Recaulk copy in the process shares, so a wait in one copy (a
 *       bundle Python loaded RTLD_LOCAL, say) is woken by a wake in another. The layout is frozen at
 *       (RECAULK_SHARE_ULOCK, 1): 64 buckets, and the bucket of an address is
 *       (((uintptr_t)addr >> 2) * 0x9E3779B97F4A7C15) >> 58, its top 6 bits (tests/share-ulock-test.sh
 *       bucket_apart). Every copy must hash alike, or a wait and a wake in two copies would miss each other, so
 *       neither may change while the version stays 1. The wait and wake logic below stays per copy and works on the
 *       block. */
#define ULOCK_BUCKETS 64
_Static_assert(ULOCK_BUCKETS == 1 << (64 - 58), "bucket_of's shift takes the top log2(ULOCK_BUCKETS) bits");
struct ulock_bucket {
    pthread_mutex_t mu;
    pthread_cond_t cv;
};
struct ulock_block {
    struct ulock_bucket bucket[ULOCK_BUCKETS];
};
RECAULK_SHARE_DEFINE(RECAULK_SHARE_ULOCK, 1, struct ulock_block, g_ulock) = {
    { [0 ... ULOCK_BUCKETS - 1] = { PTHREAD_MUTEX_INITIALIZER, PTHREAD_COND_INITIALIZER } }
};

static struct ulock_bucket *bucket_of(const void *addr) {
    return &g_ulock_shared()->bucket[(((uintptr_t)addr >> 2) * 0x9E3779B97F4A7C15ull) >> 58];
}

int __ulock_wait2(uint32_t op, void *addr, uint64_t value, uint64_t timeout_ns, uint64_t value2) {
    (void)value2;
    int is_64bit = (op & UL_OPERATION_MASK) == UL_COMPARE_AND_WAIT64;
    DBG("ulock_wait op=0x%x addr=%p val=%llu timeout=%lluns", op, addr, value, timeout_ns);

    /* Fast path: caller's value already differs — nothing to wait for. */
    uint64_t cur0 = is_64bit ? *(volatile uint64_t *)addr
                             : *(volatile uint32_t *)addr;
    if (cur0 != value) return 0;

    /* Compute absolute deadline for timed waits. */
    struct timespec deadline = {0, 0};
    int timed = timeout_ns != 0;
    if (timed) {
        struct timeval now; gettimeofday(&now, NULL);
        deadline.tv_sec  = now.tv_sec  + (time_t)(timeout_ns / 1000000000ULL);
        long add_nsec = now.tv_usec * 1000L + (long)(timeout_ns % 1000000000ULL);
        if (add_nsec >= 1000000000L) { deadline.tv_sec += 1; add_nsec -= 1000000000L; }
        deadline.tv_nsec = add_nsec;
    }

    struct ulock_bucket *blk = bucket_of(addr);
    pthread_mutex_lock(&blk->mu);
    for (;;) {
        uint64_t cur = is_64bit ? *(volatile uint64_t *)addr
                                : *(volatile uint32_t *)addr;
        if (cur != value) {
            pthread_mutex_unlock(&blk->mu);
            return 0;
        }
        int rc;
        if (timed) {
            rc = pthread_cond_timedwait(&blk->cv, &blk->mu, &deadline);
            if (rc == ETIMEDOUT) {
                pthread_mutex_unlock(&blk->mu);
                return -ETIMEDOUT;
            }
        } else {
            pthread_cond_wait(&blk->cv, &blk->mu);
        }
        /* Spurious or broadcast wake — loop will re-check the value. */
    }
}

/* __ulock_wait is the pre-10.15 entry point. Identical semantics to
 * __ulock_wait2, with two ABI differences: its timeout is in *microseconds*
 * (wait2's is nanoseconds) and it has no value2. Claude Code 2.1.214 began
 * importing it directly (earlier builds only used wait2). Forward to wait2
 * with the µs→ns conversion so both share the one condvar emulation; a 0
 * timeout means "wait forever" in both ABIs and passes through unchanged. */
int __ulock_wait(uint32_t op, void *addr, uint64_t value, uint32_t timeout_us) {
    return __ulock_wait2(op, addr, value, (uint64_t)timeout_us * 1000ULL, 0);
}

int __ulock_wake(uint32_t op, void *addr, uint64_t wake_value) {
    (void)op; (void)wake_value;
    struct ulock_bucket *blk = bucket_of(addr);
    pthread_mutex_lock(&blk->mu);
    pthread_cond_broadcast(&blk->cv);
    pthread_mutex_unlock(&blk->mu);
    return 0;
}

