/* spec: README.md "Fixes to functions 10.9 has" -- the public dylib entry. */
#include <pthread.h>
#include <time.h>

int __recaulk_pthread_cond_timedwait(pthread_cond_t *, pthread_mutex_t *, const struct timespec *);
int recaulk_export_wait(pthread_cond_t *, pthread_mutex_t *, const struct timespec *) __asm("_pthread_cond_timedwait");
int recaulk_export_wait(pthread_cond_t *cv, pthread_mutex_t *mu, const struct timespec *end) {
    return __recaulk_pthread_cond_timedwait(cv, mu, end);
}
