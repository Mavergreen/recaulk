/* Loads two Recaulk copies as bundles with dlopen(RTLD_LOCAL), as Python loads extension modules, and checks
 * that a __ulock_wait in one is woken by a __ulock_wake in the other. Links no Recaulk itself.
 *   share_ulock_host cross_wake A B
 *   share_ulock_host cross_timeout A B
 *   share_ulock_host self_wake A B
 *   share_ulock_host bucket_apart A B */
#include <dlfcn.h>
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

typedef int (*wait_fn)(void *, uint64_t, uint32_t);
typedef int (*wake_fn)(void *);
struct copy { wait_fn wait; wake_fn wake; };

static int failures;
#define CHECK(cond) do { if (!(cond)) { printf("FAIL line %d: %s\n", __LINE__, #cond); failures++; } } while (0)

static struct copy load(const char *path) {
    struct copy c;
    void *h = dlopen(path, RTLD_LOCAL | RTLD_NOW);
    if (!h) { printf("FAIL: dlopen %s: %s\n", path, dlerror()); exit(1); }
    c.wait = (wait_fn)dlsym(h, "ul_wait");
    c.wake = (wake_fn)dlsym(h, "ul_wake");
    if (!c.wait || !c.wake) { printf("FAIL: %s has no ul_wait/ul_wake\n", path); exit(1); }
    return c;
}

static double now_ms(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return tv.tv_sec * 1e3 + tv.tv_usec / 1e3;
}

/* the waiter thread waits on *wait_on; it and main share done, rc and returned_at through atomics */
static uint32_t word;
static uint32_t *wait_on = &word;
static struct copy waiter;
static int done, rc;
static double returned_at;

static int is_done(void) { return __atomic_load_n(&done, __ATOMIC_SEQ_CST); }

static void *wait_thread(void *arg) {
    (void)arg;
    int r = waiter.wait((void *)wait_on, 0, 0);
    double t = now_ms();
    __atomic_store_n(&rc, r, __ATOMIC_SEQ_CST);
    __atomic_store(&returned_at, &t, __ATOMIC_SEQ_CST);
    __atomic_store_n(&done, 1, __ATOMIC_SEQ_CST);
    return NULL;
}

/* main waits up to 2 s for the waiter to return: a wait that never returns is reported here, not left to the alarm */
static void join_within_2s(pthread_t t, double woke) {
    for (int i = 0; i < 2000 && !is_done(); i++) usleep(1000);
    if (!is_done()) { puts("FAIL: the wait was not woken within 2 s"); exit(1); }
    pthread_join(t, NULL);
    double at;
    __atomic_load(&returned_at, &at, __ATOMIC_SEQ_CST);
    CHECK(__atomic_load_n(&rc, __ATOMIC_SEQ_CST) == 0);
    CHECK(at - woke < 2000);
}

/* the waiter in copy w waits for *wait_on to leave 0; copy k wakes after it is set; the wait must return within 2 s
 * of the wake */
static void wake_case(struct copy w, struct copy k) {
    pthread_t t;
    waiter = w;
    __atomic_store_n(&done, 0, __ATOMIC_SEQ_CST);
    if (pthread_create(&t, NULL, wait_thread, NULL)) { puts("FAIL: pthread_create"); exit(1); }
    usleep(300 * 1000);
    CHECK(!is_done());
    __atomic_store_n(wait_on, 1, __ATOMIC_SEQ_CST);
    double woke = now_ms();
    k.wake((void *)wait_on);
    join_within_2s(t, woke);
}

/* spec: src/backfills/ulock.c -- the bucket a wait and a wake on ADDR meet in, frozen with (RECAULK_SHARE_ULOCK, 1) */
static unsigned bucket_of(const void *addr) {
    return (unsigned)((((uintptr_t)addr >> 2) * 0x9E3779B97F4A7C15ull) >> 58);
}

int main(int argc, char **argv) {
    if (argc < 4) { puts("usage: share_ulock_host CASE A B"); return 2; }
    const char *c = argv[1];
    alarm(30);
    struct copy a = load(argv[2]), b = load(argv[3]);
    if (!strcmp(c, "cross_wake")) {
        wake_case(a, b);
    } else if (!strcmp(c, "self_wake")) {
        wake_case(a, a);
        __atomic_store_n(&word, 0, __ATOMIC_SEQ_CST);
        wake_case(b, b);
    } else if (!strcmp(c, "bucket_apart")) {
        /* a waiter on Y in A; Y changes with no wake, and B wakes X, in another bucket: the waiter on Y does not see
         * the wake on X, so it is still waiting until B wakes Y. (With every address in one bucket, the wake on X
         * would have woken it to find Y changed.) */
        static uint32_t words[64];
        uint32_t *x = &words[0], *y = NULL;
        for (int i = 1; i < 64 && !y; i++) if (bucket_of(&words[i]) != bucket_of(x)) y = &words[i];
        if (!y) { puts("FAIL: no two of 64 words fall in different buckets"); return 1; }
        pthread_t t;
        waiter = a;
        wait_on = y;
        if (pthread_create(&t, NULL, wait_thread, NULL)) { puts("FAIL: pthread_create"); return 1; }
        usleep(300 * 1000);
        CHECK(!is_done());
        __atomic_store_n(y, 1, __ATOMIC_SEQ_CST);
        b.wake((void *)x);
        usleep(300 * 1000);
        if (is_done()) puts("FAIL: a wake on X returned the waiter on Y, in another bucket");
        CHECK(!is_done());
        double woke = now_ms();
        b.wake((void *)y);
        join_within_2s(t, woke);
    } else if (!strcmp(c, "cross_timeout")) {
        static volatile uint32_t w2;
        double t0 = now_ms();
        int r = a.wait((void *)&w2, 0, 200 * 1000);
        double dt = now_ms() - t0;
        CHECK(r == -ETIMEDOUT);
        CHECK(dt >= 150 && dt <= 1000);
        /* a waker in another copy that wakes nothing does not disturb it */
        t0 = now_ms();
        b.wake((void *)&w2);
        r = b.wait((void *)&w2, 0, 200 * 1000);
        dt = now_ms() - t0;
        CHECK(r == -ETIMEDOUT);
        CHECK(dt >= 150 && dt <= 1000);
    } else {
        printf("unknown case %s\n", c);
        return 2;
    }
    if (!failures) printf("ok %s\n", c);
    return failures != 0;
}
