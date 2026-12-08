/* Loads Recaulk copies as bundles with dlopen(RTLD_LOCAL), as Python loads extension modules, and checks
 * which copy's block each one uses. Links no Recaulk itself.
 *   share_anchor_host same_block A B
 *   share_anchor_host global_stays_global A B
 *   share_anchor_host concurrent_first_use A B
 *   share_anchor_host dlclose_anchor A B C       (C: a copy never asked, the control that bundles do unload)
 *   share_anchor_host version_mismatch A B C2    (C2: a copy carrying the first block at version 2)
 *   share_anchor_host size_mismatch A B W        (W: a copy carrying the first block's id and version at another size)
 *   share_anchor_host race_shift A V2 R          (R: a copy whose lookup calls back between reading a carrier and
 *                                                 pinning it; V2 is dlclosed there, below the carrier A)
 *   share_anchor_host race_unload A B R          (A, the first carrier, is dlclosed there before it is pinned)
 *   share_anchor_host stable_dladdr_fail A B R   (dladdr fails for A's header, with the list unchanged)
 *   share_anchor_host unpinnable A B R           (pinning A fails, with the list unchanged)
 *   share_anchor_host foreign_abi F B            (F: a copy whose section holds a record of a later ABI before its
 *                                                 ABI 1 record of the first block)
 *   share_anchor_host dylib_after_bundle A B DYLIB OFFSET
 *                                                (OFFSET: ___recaulk_share_block's distance from DYLIB's
 *                                                 Mach-O header, read with nm when the test was built) */
#include <dlfcn.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define TEST_ID 0x7e570001
typedef void *(*probe_fn)(int, int);
typedef void *(*share_fn)(uint32_t, uint32_t, size_t, void *);
struct share_test_block { int value; };

static int failures;
#define CHECK(cond) do { if (!(cond)) { printf("FAIL line %d: %s\n", __LINE__, #cond); failures++; } } while (0)

static probe_fn load(const char *path) {
    void *h = dlopen(path, RTLD_LOCAL | RTLD_NOW);
    if (!h) { printf("FAIL: dlopen %s: %s\n", path, dlerror()); exit(1); }
    probe_fn p = (probe_fn)dlsym(h, "probe_block");
    if (!p) { printf("FAIL: %s has no probe_block\n", path); exit(1); }
    return p;
}

/* the race copy's hook (share.c's steps: READ 0, DLADDR 1, PIN 2): the first READ does the case's dlclose, every
 * READ is counted, and DLADDR or PIN fails for the image the case names */
static void *race_victim;
static const void *fail_dladdr, *fail_pin;
static int between_calls, dladdr_fails, pin_fails;
static int hook(int step, const void *image) {
    switch (step) {
    case 0:
        if (between_calls++ == 0 && race_victim && dlclose(race_victim) != 0) printf("FAIL: dlclose in between: %s\n", dlerror());
        return 0;
    case 1: if (image == fail_dladdr) { dladdr_fails++; return 1; } return 0;
    case 2: if (image == fail_pin) { pin_fails++; return 1; } return 0;
    }
    return 0;
}
typedef void (*set_hook_fn)(int (*)(int, const void *));
static probe_fn load_race(const char *path) {
    void *h = dlopen(path, RTLD_LOCAL | RTLD_NOW);
    if (!h) { printf("FAIL: dlopen %s: %s\n", path, dlerror()); exit(1); }
    set_hook_fn set = (set_hook_fn)dlsym(h, "share_test_set_hook");
    probe_fn p = (probe_fn)dlsym(h, "probe_block");
    if (!set || !p) { printf("FAIL: %s is not a race copy\n", path); exit(1); }
    set(hook);
    return p;
}

/* the Mach-O header of the image holding P */
static const void *image_of(const void *p) {
    Dl_info info;
    return dladdr(p, &info) ? info.dli_fbase : NULL;
}

static int still_loaded(const char *path) {
    return dlopen(path, RTLD_LOCAL | RTLD_NOLOAD) != NULL;
}

/* concurrent_first_use: THREADS threads per bundle wait at a gate, then all make their bundle's first call */
#define THREADS 8
static pthread_mutex_t gate_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t gate_cv = PTHREAD_COND_INITIALIZER;
static int gate_waiting, gate_open;
struct racer { probe_fn probe; void *got; };
static void *race(void *arg) {
    struct racer *r = arg;
    pthread_mutex_lock(&gate_mu);
    if (++gate_waiting == 2 * THREADS) { gate_open = 1; pthread_cond_broadcast(&gate_cv); }
    while (!gate_open) pthread_cond_wait(&gate_cv, &gate_mu);
    pthread_mutex_unlock(&gate_mu);
    r->got = r->probe(TEST_ID, 1);
    return NULL;
}

int main(int argc, char **argv) {
    if (argc < 4) { puts("usage: share_anchor_host CASE A B [C | DYLIB OFFSET]"); return 2; }
    const char *c = argv[1];
    /* a lookup that never ends fails the case rather than hanging the test */
    alarm(30);
    if (!strcmp(c, "same_block")) {
        probe_fn a = load(argv[2]), b = load(argv[3]);
        /* B asks first: the anchor is the first image in dyld order, not the first to ask */
        void *pb = b(TEST_ID, 1), *pa = a(TEST_ID, 1);
        CHECK(pa == a(0, 1));
        CHECK(pb == pa);
        CHECK(b(0, 1) != a(0, 1));
        /* the second record in each image's section is found as well */
        CHECK(b(TEST_ID + 1, 1) == a(0, 2));
        CHECK(a(TEST_ID + 1, 1) == a(0, 2));
        /* a version, or an id, no image carries: the copy's own */
        CHECK(b(TEST_ID, 7) == b(0, 1));
        CHECK(b(TEST_ID + 2, 1) == b(0, 1));
        ((struct share_test_block *)pa)->value = 42;
        CHECK(((struct share_test_block *)pb)->value == 42);
        /* pinning A did not make the exports of a bundle loaded RTLD_LOCAL global */
        CHECK(dlsym(RTLD_DEFAULT, "probe_block") == NULL);
    } else if (!strcmp(c, "global_stays_global")) {
        /* A loaded RTLD_GLOBAL, then pinned by B's first use: its exports stay global */
        if (!dlopen(argv[2], RTLD_GLOBAL | RTLD_NOW)) { printf("FAIL: dlopen %s: %s\n", argv[2], dlerror()); return 1; }
        probe_fn a = (probe_fn)dlsym(RTLD_DEFAULT, "probe_block");
        CHECK(a != NULL);
        if (!a) return 1;
        probe_fn b = load(argv[3]);
        CHECK(b(TEST_ID, 1) == a(0, 1));
        CHECK((probe_fn)dlsym(RTLD_DEFAULT, "probe_block") == a);
    } else if (!strcmp(c, "concurrent_first_use")) {
        probe_fn a = load(argv[2]), b = load(argv[3]);
        pthread_t t[2 * THREADS];
        struct racer r[2 * THREADS];
        for (int i = 0; i < 2 * THREADS; i++) {
            r[i].probe = i % 2 ? b : a;
            r[i].got = NULL;
            if (pthread_create(&t[i], NULL, race, &r[i])) { puts("FAIL: pthread_create"); return 1; }
        }
        for (int i = 0; i < 2 * THREADS; i++) pthread_join(t[i], NULL);
        for (int i = 0; i < 2 * THREADS; i++) CHECK(r[i].got == a(0, 1));
    } else if (!strcmp(c, "dlclose_anchor")) {
        if (argc < 5) { puts("dlclose_anchor needs A B C"); return 2; }
        void *ha = dlopen(argv[2], RTLD_LOCAL | RTLD_NOW);
        if (!ha) { printf("FAIL: dlopen %s: %s\n", argv[2], dlerror()); return 1; }
        probe_fn a = (probe_fn)dlsym(ha, "probe_block");
        void *pa = a(TEST_ID, 1);
        CHECK(pa == a(0, 1));
        ((struct share_test_block *)pa)->value = 7;
        CHECK(dlclose(ha) == 0);
        CHECK(still_loaded(argv[2]));
        probe_fn b = load(argv[3]);
        /* B, loaded where an unloaded A was, could get A's old address for its own block: so B's own differs, and
         * the block B uses still holds what was written through A's */
        CHECK(b(TEST_ID, 1) == pa);
        CHECK(b(0, 1) != pa);
        CHECK(((struct share_test_block *)b(TEST_ID, 1))->value == 7);
        /* control: a copy that never asked for a block is not pinned, and dlclose unloads it */
        void *hc = dlopen(argv[4], RTLD_LOCAL | RTLD_NOW);
        if (!hc) { printf("FAIL: dlopen %s: %s\n", argv[4], dlerror()); return 1; }
        CHECK(dlclose(hc) == 0);
        CHECK(!still_loaded(argv[4]));
    } else if (!strcmp(c, "version_mismatch")) {
        if (argc < 5) { puts("version_mismatch needs A B C2"); return 2; }
        /* C2 loads first, so the first carrier of the id in dyld order carries it at version 2 */
        probe_fn c2 = load(argv[4]), a = load(argv[2]), b = load(argv[3]);
        CHECK(c2(TEST_ID, 2) == c2(0, 1));
        CHECK(a(TEST_ID, 1) == a(0, 1));
        CHECK(b(TEST_ID, 1) == a(0, 1));
        CHECK(c2(0, 1) != a(0, 1));
        /* C2's second block is at version 1, and the first image carrying that is C2 */
        CHECK(a(TEST_ID + 1, 1) == c2(0, 2));
    } else if (!strcmp(c, "size_mismatch")) {
        if (argc < 5) { puts("size_mismatch needs A B W"); return 2; }
        /* W loads first, so the first carrier of the id and version in dyld order carries it at another size */
        probe_fn w = load(argv[4]), a = load(argv[2]), b = load(argv[3]);
        /* A and B ask first and share A's block; W's lookup then returns W's own, and what W writes there A and B
         * do not see */
        CHECK(a(TEST_ID, 1) == a(0, 1));
        CHECK(b(TEST_ID, 1) == a(0, 1));
        void *pw = w(TEST_ID, 1);
        CHECK(pw == w(0, 1));
        CHECK(image_of(pw) == image_of((const void *)w));
        ((struct share_test_block *)a(0, 1))->value = 0;
        ((struct share_test_block *)pw)->value = 5;
        CHECK(((struct share_test_block *)b(TEST_ID, 1))->value == 0);
    } else if (!strcmp(c, "race_shift")) {
        if (argc < 5) { puts("race_shift needs A V2 R"); return 2; }
        /* V2 (no carrier of the id at version 1) sits below A; dlclosing it between R's read of A and its pin moves
         * every later image down one place, so the pin must still be A's */
        void *hv = dlopen(argv[3], RTLD_LOCAL | RTLD_NOW);
        if (!hv) { printf("FAIL: dlopen %s: %s\n", argv[3], dlerror()); return 1; }
        void *ha = dlopen(argv[2], RTLD_LOCAL | RTLD_NOW);
        if (!ha) { printf("FAIL: dlopen %s: %s\n", argv[2], dlerror()); return 1; }
        probe_fn a = (probe_fn)dlsym(ha, "probe_block");
        void *own_a = a(0, 1);
        probe_fn r = load_race(argv[4]);
        race_victim = hv;
        CHECK(r(TEST_ID, 1) == own_a);
        CHECK(!still_loaded(argv[3]));
        CHECK(between_calls >= 1);
        /* A is pinned: the host's dlclose leaves it loaded, so the block R keeps is still mapped */
        CHECK(dlclose(ha) == 0);
        CHECK(still_loaded(argv[2]));
    } else if (!strcmp(c, "race_unload")) {
        if (argc < 5) { puts("race_unload needs A B R"); return 2; }
        /* A, the first carrier, unloads between R's read of it and its pin: the lookup starts again and finds B,
         * now where A was, rather than passing over it */
        void *ha = dlopen(argv[2], RTLD_LOCAL | RTLD_NOW);
        if (!ha) { printf("FAIL: dlopen %s: %s\n", argv[2], dlerror()); return 1; }
        probe_fn b = load(argv[3]), r = load_race(argv[4]);
        race_victim = ha;
        CHECK(r(TEST_ID, 1) == b(0, 1));
        CHECK(!still_loaded(argv[2]));
        CHECK(b(TEST_ID, 1) == b(0, 1));
        CHECK(between_calls == 2);
    } else if (!strcmp(c, "stable_dladdr_fail") || !strcmp(c, "unpinnable")) {
        /* A, the first carrier, cannot be resolved (an image dladdr does not know) or cannot be pinned, and nothing
         * moves: the lookup passes over it, in finite time, and B, the next carrier, is the anchor */
        void *ha = dlopen(argv[2], RTLD_LOCAL | RTLD_NOW);
        if (!ha) { printf("FAIL: dlopen %s: %s\n", argv[2], dlerror()); return 1; }
        probe_fn a = (probe_fn)dlsym(ha, "probe_block");
        probe_fn b = load(argv[3]), r = load_race(argv[4]);
        const void *image_a = image_of((const void *)a);
        CHECK(image_a != NULL);
        if (!strcmp(c, "unpinnable")) fail_pin = image_a; else fail_dladdr = image_a;
        CHECK(r(TEST_ID, 1) == b(0, 1));
        CHECK(r(0, 1) != b(0, 1));
        CHECK(dladdr_fails + pin_fails >= 1);
        CHECK(!strcmp(c, "unpinnable") ? pin_fails >= 1 && dladdr_fails == 0 : dladdr_fails >= 1 && pin_fails == 0);
        /* A was never pinned, so dlclose unloads it */
        CHECK(dlclose(ha) == 0);
        CHECK(!still_loaded(argv[2]));
    } else if (!strcmp(c, "foreign_abi")) {
        /* F loads first, so it is the first carrier: B steps over F's record of a later ABI and finds F's ABI 1
         * record after it, rather than stopping at the record it cannot read and passing F over */
        probe_fn f = load(argv[2]), b = load(argv[3]);
        CHECK(b(TEST_ID, 1) == f(0, 1));
        CHECK(f(TEST_ID, 1) == f(0, 1));
        CHECK(b(0, 1) != f(0, 1));
    } else if (!strcmp(c, "dylib_after_bundle")) {
        if (argc < 6) { puts("dylib_after_bundle needs A B DYLIB OFFSET"); return 2; }
        probe_fn a = load(argv[2]);
        if (!dlopen(argv[4], RTLD_LOCAL | RTLD_NOW)) { printf("FAIL: dlopen %s: %s\n", argv[4], dlerror()); return 1; }
        char want[PATH_MAX], got[PATH_MAX];
        if (!realpath(argv[4], want)) { printf("FAIL: realpath %s\n", argv[4]); return 1; }
        const struct mach_header *mh = NULL;
        for (uint32_t i = 0; i < _dyld_image_count(); i++) {
            const char *n = _dyld_get_image_name(i);
            if (n && realpath(n, got) && !strcmp(got, want)) { mh = _dyld_get_image_header(i); break; }
        }
        if (!mh) { printf("FAIL: dyld lists no image %s\n", want); return 1; }
        share_fn dylib_share = (share_fn)(uintptr_t)((const char *)mh + strtoull(argv[5], NULL, 0));
        struct share_test_block mine;
        /* the dylib asks before A has: A is still the anchor */
        CHECK(dylib_share(TEST_ID, 1, sizeof mine, &mine) == a(0, 1));
        CHECK(a(TEST_ID, 1) == a(0, 1));
        probe_fn b = load(argv[3]);
        CHECK(b(TEST_ID, 1) == a(0, 1));
        /* control: the function reached is the dylib's lookup, which answers its own for what nobody carries */
        CHECK(dylib_share(TEST_ID, 1, sizeof mine + 1, &mine) == (void *)&mine);
        CHECK(dylib_share(TEST_ID, 9, sizeof mine, &mine) == (void *)&mine);
    } else {
        printf("unknown case %s\n", c);
        return 2;
    }
    if (!failures) printf("ok %s\n", c);
    return failures != 0;
}
