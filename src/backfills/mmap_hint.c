/*
 * mmap that honours a free address hint, as macOS 10.11 and later do -- Recaulk's own.
 *
 * platform: xnu-2422.115.4 (10.9) osfmk/vm/vm_map.c vm_map_enter, the VM_FLAGS_ANYWHERE path that a mmap without
 * MAP_FIXED takes: when the hint lies below the entry after map->first_free, that is, in the first free hole of the
 * address space, it sets start = first_free->vme_end and so returns the lowest free address, whatever the hint. A
 * hint in any later hole is looked up and honoured. xnu-2782 (10.10) has the same code; xnu-3248 (10.11) searches
 * its hole list from the hint instead. Measured on 10.9.5: 200 of 200 hints in the first hole missed
 * (tests/mmap-hint-test.sh); jdk-25 saw 3,000 of 3,000 4 TB hints miss, and hotspot's ZGC reservation, which tries
 * 8,192 hints, gave up on about one JVM start in a few hundred.
 *
 * So on a kernel before xnu-3248, a mmap with a nonzero hint and neither MAP_FIXED nor MAP_JIT first reserves
 * exactly the hint's pages, [round_page(hint), + round_page(len)), with mach_vm_allocate(VM_FLAGS_FIXED). That
 * fails if anything is there, so it doubles as an atomic test that the range is free, and nothing else can take
 * the range once it holds. It then calls the system's mmap with MAP_FIXED at that address, every other argument
 * as given, which replaces the reservation atomically (kern_mman.c: VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE; a failed
 * overwrite restores what it replaced). If the range is not free, or that call fails (the reservation is then
 * given back), the system's mmap runs with the original arguments, so the result and errno are the system's. A
 * hint is rounded up to a page as the kernel rounds it; the library's mmap refuses an offset inside a page, so the
 * kernel's file-offset adjustment never moves it. MAP_JIT takes a random address on 10.14 and later and is left
 * alone. File mappings get the same treatment: MAP_FIXED over a reservation maps the same file pages.
 *
 * The system's mmap is libsystem_kernel's (its argument checks and its malloc-stack logging included), looked up
 * once by name, never this file's.
 *
 * mmap is a 10.9 export, so here it is weak and hidden (build/image-local-shadows.txt): it binds only inside the
 * image that links librecaulk.a, and yields to the public one src/overrides/mmap_jit.c gives libRecaulkSystem.dylib.
 * No header renames it: the SDK declares mmap with an asm label of its own (__DARWIN_ALIAS), which a second label
 * would conflict with, so a program reaches it by link order, as clang22's configuration gives it (librecaulk.a
 * before libSystem).
 */
#include <dlfcn.h>
#include <errno.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <stdint.h>
#include <sys/mman.h>
#include <sys/types.h>

#include "../xnu_version.h"

#ifndef MAP_JIT
#define MAP_JIT 0x0800
#endif
/* platform: the hint path runs only on 10.9 and 10.10, x86_64 with 4 KB pages */
#define HINT_PAGE_MASK 4095ULL

void *__recaulk_mmap(void *addr, size_t len, int prot, int flags, int fd, off_t offset);

typedef void *(*mmap_fn)(void *, size_t, int, int, int, off_t);
extern void *__mmap(void *addr, size_t len, int prot, int flags, int fd, off_t offset);

/* libsystem_kernel's mmap; RTLD_NEXT if the image cannot be named; the bare system call stub as a last resort */
static mmap_fn system_mmap(void) {
    static mmap_fn found;
    mmap_fn f = __atomic_load_n(&found, __ATOMIC_ACQUIRE);
    if (!f) {
        void *k = dlopen("/usr/lib/system/libsystem_kernel.dylib", RTLD_LAZY | RTLD_LOCAL | RTLD_NOLOAD);
        if (k) f = (mmap_fn)dlsym(k, "mmap");
        if (!f) f = (mmap_fn)dlsym(RTLD_NEXT, "mmap");
        if (!f) f = __mmap;
        __atomic_store_n(&found, f, __ATOMIC_RELEASE);
    }
    return f;
}

/* platform: xnu-3248 (OS X 10.11) honours a hint in any free hole (vm_map_enter's hole list) */
static int ignores_first_hole_hint(void) {
    static int known = -1;
    int k = __atomic_load_n(&known, __ATOMIC_RELAXED);
    if (k < 0) {
        int major = recaulk_xnu_major();
        k = major > 0 && major < 3248;
        __atomic_store_n(&known, k, __ATOMIC_RELAXED);
    }
    return k;
}

void *__recaulk_mmap(void *addr, size_t len, int prot, int flags, int fd, off_t offset) {
    mmap_fn sys = system_mmap();
    if (addr && len && !(flags & (MAP_FIXED | MAP_JIT)) && ignores_first_hole_hint()) {
        mach_vm_address_t at = ((mach_vm_address_t)(uintptr_t)addr + HINT_PAGE_MASK) & ~(mach_vm_address_t)HINT_PAGE_MASK;
        mach_vm_size_t size = ((mach_vm_size_t)len + HINT_PAGE_MASK) & ~(mach_vm_size_t)HINT_PAGE_MASK;
        if (at >= (uintptr_t)addr && size >= len && at + size > at
            && mach_vm_allocate(mach_task_self(), &at, size, VM_FLAGS_FIXED) == KERN_SUCCESS) {
            int saved = errno;
            void *p = sys((void *)(uintptr_t)at, len, prot, flags | MAP_FIXED, fd, offset);
            if (p != MAP_FAILED) return p;
            (void)mach_vm_deallocate(mach_task_self(), at, size);
            errno = saved;
        }
    }
    return sys(addr, len, prot, flags, fd, offset);
}

__attribute__((weak, visibility("hidden"))) void *recaulk_mmap(void *, size_t, int, int, int, off_t) __asm("_mmap");
__attribute__((weak, visibility("hidden"))) void *recaulk_mmap(void *addr, size_t len, int prot, int flags, int fd,
                                                              off_t offset) {
    return __recaulk_mmap(addr, len, prot, flags, fd, offset);
}
