/* mmap with a free address hint and no MAP_FIXED returns the hint; everything else is as the system's mmap.
 *   mmap_hint fixed     every case below, through whichever mmap the program was linked to
 *   mmap_hint defect    only the hit count, which 10.9's own mmap misses: prints "hits N/200" and fails if all hit
 *   mmap_hint nodl      built with -DRECAULK_COUNT_DL: the hint path, MAP_JIT and a failing call make no dlopen or
 *                       dlsym, which take dyld's lock (an allocator holding its own lock in mmap would deadlock
 *                       against a thread in dlopen); this program's own dlopen and dlsym count them
 * Each mapping is small, so nothing large is ever mapped; the hints lie in the first free hole of the address space,
 * where 10.9 ignores them, and the other cases at 5 TB and up. */
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#ifndef MAP_JIT
#define MAP_JIT 0x0800 /* 10.14 */
#endif
#define TB (1ULL << 40)
#define GB (1ULL << 30)
#define N 200
#define PAGE 4096UL

static int failures;

#ifdef RECAULK_COUNT_DL
/* platform: a static link binds librecaulk.a's references to this program's own definitions */
static int dl_calls;
void *dlopen(const char *path, int mode) { (void)path; (void)mode; dl_calls++; return NULL; }
void *dlsym(void *handle, const char *name) { (void)handle; (void)name; dl_calls++; return NULL; }
#endif
#define CHECK(cond) do { if (!(cond)) { printf("FAIL line %d: %s\n", __LINE__, #cond); failures++; } } while (0)

/* The first free hole of the address space, where 10.9's mmap puts any hint that lies in it: hint-less one-page
 * mmaps fill the lowest free pages until one lands at the start of a hole with room for the hints (small holes
 * between images fill up first). The fill stays mapped while the hints run, so the hole stays first. */
#define FILL 4096
static char *fill[FILL];
static int nfill;
static int hits(void) {
    int n = 0;
    char *base = NULL;
    mach_vm_address_t next = 0;
    uint64_t step = 0;
    while (nfill < FILL) {
        base = mmap(NULL, PAGE, PROT_READ, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (base == MAP_FAILED) { puts("FAIL: a hint-less mmap"); failures++; break; }
        fill[nfill++] = base;
        next = (mach_vm_address_t)(uintptr_t)base + PAGE;
        mach_vm_size_t size = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t obj = MACH_PORT_NULL;
        if (mach_vm_region(mach_task_self(), &next, &size, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count,
                           &obj) != KERN_SUCCESS) next = (mach_vm_address_t)0x7f0000000000ULL;
        step = ((next - ((uintptr_t)base + PAGE)) / (N + 2)) & ~(uint64_t)(PAGE - 1);
        if (step > GB) step = GB;
        if (step >= 32 * PAGE) break;
    }
    if (step < 32 * PAGE) {
        printf("FAIL: no free hole with room for %d hints in the first %d\n", N, nfill);
        failures++;
        base = NULL;
    }
    for (int i = 0; base && i < N; i++) {
        char *hint = base + PAGE + (uint64_t)(i + 1) * step;
        char *p = mmap(hint, 16 * PAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (p == MAP_FAILED) { printf("FAIL: mmap %d: %s\n", i, strerror(errno)); failures++; continue; }
        if (p == hint) n++;
        p[0] = 1; /* the mapping is usable */
        munmap(p, 16 * PAGE);
    }
    while (nfill) munmap(fill[--nfill], PAGE);
    return n;
}

typedef void *(*mmap_fn)(void *, size_t, int, int, int, off_t);

/* the result and errno of mmap and of the system's own, each with this hint; the system's at hint + 1 GB, so neither
 * sees the other's mapping */
static void same_failure(mmap_fn sys, const char *what, char *hint, size_t len, int prot, int flags, int fd, off_t off) {
    errno = 0;
    void *ours = mmap(hint, len, prot, flags, fd, off);
    int ours_errno = errno;
    errno = 0;
    void *theirs = sys(hint + GB, len, prot, flags, fd, off);
    int their_errno = errno;
    if (ours != MAP_FAILED || theirs != MAP_FAILED || ours_errno != their_errno) {
        printf("FAIL: %s: mmap gave %p errno %d, the system's %p errno %d\n", what, ours, ours_errno, theirs, their_errno);
        failures++;
    }
    if (ours != MAP_FAILED) munmap(ours, len);
    if (theirs != MAP_FAILED) munmap(theirs, len);
}

int main(int argc, char **argv) {
    if (argc != 2) { puts("usage: mmap_hint fixed|defect|nodl"); return 2; }
#ifdef RECAULK_COUNT_DL
    if (!strcmp(argv[1], "nodl")) {
        int n = hits();
        void *j = mmap(NULL, PAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
        void *j2 = mmap(NULL, PAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
        CHECK(j != MAP_FAILED && j2 != MAP_FAILED);
        if (j != MAP_FAILED) munmap(j, PAGE);
        if (j2 != MAP_FAILED) munmap(j2, PAGE);
        CHECK(mmap(NULL, 0, PROT_READ, MAP_PRIVATE | MAP_ANON, -1, 0) == MAP_FAILED && errno == EINVAL);
        printf("hits %d/%d, %d dlopen or dlsym calls\n", n, N, dl_calls);
        CHECK(n == N);
        CHECK(dl_calls == 0);
        if (!failures) puts("ok");
        return failures != 0;
    }
#endif
    int n = hits();
    printf("hits %d/%d\n", n, N);
    if (!strcmp(argv[1], "defect")) {
        if (n == N) { puts("FAIL: every hint hit, so this mmap does not have 10.9's defect"); return 1; }
        return failures != 0;
    }
    if (strcmp(argv[1], "fixed")) { puts("usage: mmap_hint fixed|defect"); return 2; }
    CHECK(n == N);

    /* a hint over an occupied range falls back, and the mapping there is untouched */
    char *occ = (char *)(uintptr_t)(5 * TB);
    char *m = mmap(occ, PAGE, PROT_READ | PROT_WRITE, MAP_FIXED | MAP_PRIVATE | MAP_ANON, -1, 0);
    CHECK(m == occ);
    if (m == occ) {
        memset(m, 0x5a, PAGE);
        char *p = mmap(occ, 2 * PAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        CHECK(p != MAP_FAILED && p != occ);
        if (p != MAP_FAILED) munmap(p, 2 * PAGE);
        /* a hint whose range only ends in the occupied page falls back too */
        p = mmap(occ - PAGE, 2 * PAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        CHECK(p != MAP_FAILED && p != occ - PAGE);
        if (p != MAP_FAILED) munmap(p, 2 * PAGE);
        int intact = 1;
        for (size_t i = 0; i < PAGE; i++) if ((unsigned char)m[i] != 0x5a) intact = 0;
        CHECK(intact);
        /* MAP_FIXED replaces it, as ever */
        char *f = mmap(occ, PAGE, PROT_READ | PROT_WRITE, MAP_FIXED | MAP_PRIVATE | MAP_ANON, -1, 0);
        CHECK(f == occ);
        if (f == occ) CHECK(f[0] == 0);
        munmap(occ, PAGE);
    }

    /* MAP_FIXED at a free address */
    char *fx = (char *)(uintptr_t)(5 * TB + 8 * GB);
    char *f = mmap(fx, PAGE, PROT_READ, MAP_FIXED | MAP_PRIVATE | MAP_ANON, -1, 0);
    CHECK(f == fx);
    if (f != MAP_FAILED) munmap(f, PAGE);

    /* MAP_JIT is dropped where the kernel predates 10.14's, as libRecaulkSystem.dylib's mmap drops it: 10.9's
       (xnu-2422 vm_map_enter, map->jit_entry_exists) allows one MAP_JIT region per process and refuses the next */
    char *jit[3];
    for (int i = 0; i < 3; i++) {
        jit[i] = mmap(NULL, PAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
        CHECK(jit[i] != MAP_FAILED);
        if (jit[i] != MAP_FAILED) jit[i][0] = 1;
    }
    for (int i = 0; i < 3; i++) if (jit[i] != MAP_FAILED) munmap(jit[i], PAGE);

    /* a call that succeeds leaves errno alone, the hint path's included */
    errno = 1234;
    char *eh = (char *)(uintptr_t)(5 * TB + 12 * GB);
    char *ep = mmap(eh, PAGE, PROT_READ, MAP_PRIVATE | MAP_ANON, -1, 0);
    CHECK(ep == eh && errno == 1234);
    if (ep != MAP_FAILED) munmap(ep, PAGE);
    errno = 1234;
    ep = mmap(NULL, PAGE, PROT_READ, MAP_PRIVATE | MAP_ANON, -1, 0);
    CHECK(ep != MAP_FAILED && errno == 1234);
    if (ep != MAP_FAILED) munmap(ep, PAGE);

    /* no hint: somewhere */
    char *z = mmap(NULL, PAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    CHECK(z != MAP_FAILED && z != NULL);
    if (z != MAP_FAILED) munmap(z, PAGE);

    /* a hint inside a page is rounded up to the next page, as the kernel rounds it */
    char *odd = (char *)(uintptr_t)(5 * TB + 16 * GB + 123);
    char *o = mmap(odd, PAGE, PROT_READ, MAP_PRIVATE | MAP_ANON, -1, 0);
    CHECK(o == (char *)(uintptr_t)(5 * TB + 16 * GB + PAGE));
    if (o != MAP_FAILED) munmap(o, PAGE);

    /* a file mapped at a hint, from a page in, holds that page's bytes */
    char path[] = "/tmp/mmap_hint.XXXXXX";
    int fd = mkstemp(path);
    CHECK(fd >= 0);
    if (fd >= 0) {
        unlink(path);
        unsigned char buf[3 * PAGE];
        for (size_t i = 0; i < sizeof buf; i++) buf[i] = (unsigned char)(i * 7 + 3);
        CHECK(write(fd, buf, sizeof buf) == (ssize_t)sizeof buf);
        char *fh = (char *)(uintptr_t)(5 * TB + 24 * GB);
        unsigned char *fm = mmap(fh, 2 * PAGE, PROT_READ, MAP_PRIVATE, fd, PAGE);
        CHECK(fm == (unsigned char *)fh);
        if (fm != MAP_FAILED) {
            CHECK(!memcmp(fm, buf + PAGE, 2 * PAGE));
            munmap(fm, 2 * PAGE);
        }
        /* a shared mapping writes through */
        unsigned char *sm = mmap(fh + GB, PAGE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        CHECK(sm == (unsigned char *)fh + GB);
        if (sm != MAP_FAILED) {
            sm[0] = 0xee;
            CHECK(msync(sm, PAGE, MS_SYNC) == 0);
            unsigned char b = 0;
            CHECK(pread(fd, &b, 1, 0) == 1 && b == 0xee);
            munmap(sm, PAGE);
        }
        close(fd);
    }

    /* a failing call fails with the system's errno */
    void *k = dlopen("/usr/lib/system/libsystem_kernel.dylib", RTLD_LAZY | RTLD_NOLOAD);
    mmap_fn sys = k ? (mmap_fn)dlsym(k, "mmap") : NULL;
    CHECK(sys != NULL);
    if (sys) {
        char *e = (char *)(uintptr_t)(6 * TB);
        same_failure(sys, "a bad descriptor", e, PAGE, PROT_READ, MAP_PRIVATE, 9999, 0);
        same_failure(sys, "descriptor -1 without MAP_ANON", e, PAGE, PROT_READ, MAP_SHARED, -1, 0);
        same_failure(sys, "length 0", e, 0, PROT_READ, MAP_PRIVATE | MAP_ANON, -1, 0);
        same_failure(sys, "an offset inside a page", e, PAGE, PROT_READ, MAP_PRIVATE | MAP_ANON, -1, 1);
        same_failure(sys, "neither shared nor private", e, PAGE, PROT_READ, MAP_ANON, -1, 0);
        int dir = open("/", 0);
        if (dir >= 0) {
            same_failure(sys, "a directory", e, PAGE, PROT_READ, MAP_PRIVATE, dir, 0);
            close(dir);
        }
    }
    if (!failures) puts("ok");
    return failures != 0;
}
