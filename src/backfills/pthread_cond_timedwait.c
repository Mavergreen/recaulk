/* spec: README.md "Fixes to functions 10.9 has" -- on 13F1911 a deadline 2^56
 * seconds away can yield ETIMEDOUT immediately. Keep each absolute wait
 * within a tested interval. Only a timeout on an intermediate deadline
 * calls for another wait. libSystem still handles cancellation and locking.
 */
#include <dlfcn.h>
#include <errno.h>
#include <pthread.h>
#include <time.h>

typedef int wait_fn(pthread_cond_t *, pthread_mutex_t *, const struct timespec *);

int __recaulk_pthread_cond_timedwait(pthread_cond_t *cv, pthread_mutex_t *mu, const struct timespec *end) {
    static wait_fn *system;
    wait_fn *wait = __atomic_load_n(&system, __ATOMIC_ACQUIRE);
    if (!wait) {
        wait = (wait_fn *)dlsym(RTLD_NEXT, "pthread_cond_timedwait");
        if (!wait) return ENOSYS;
        __atomic_store_n(&system, wait, __ATOMIC_RELEASE);
    }
    /* Ordinary deadlines need no extra clock read. Preserve invalid inputs
     * for the system implementation. Compare by subtraction only once both
     * seconds are nonnegative and ordered. */
    if (end && end->tv_sec > 0x7fffffff && end->tv_nsec >= 0 && end->tv_nsec < 1000000000L) {
        const time_t span = 1L << 30;
        for (;;) {
            time_t now = time(NULL);
            if (now < 0 || end->tv_sec <= now || end->tv_sec - now <= span) break;
            struct timespec next = {now + span, 0};
            int rc = wait(cv, mu, &next);
            if (rc != ETIMEDOUT) return rc;
        }
    }
    return wait(cv, mu, end);
}

__attribute__((weak, visibility("hidden"))) wait_fn recaulk_wait __asm("_pthread_cond_timedwait");
int recaulk_wait(pthread_cond_t *cv, pthread_mutex_t *mu, const struct timespec *end) {
    return __recaulk_pthread_cond_timedwait(cv, mu, end);
}
