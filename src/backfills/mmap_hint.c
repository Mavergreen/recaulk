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
 * kernel's file-offset adjustment never moves it. File mappings get the same treatment: MAP_FIXED over a
 * reservation maps the same file pages.
 *
 * MAP_JIT is dropped on a kernel before 10.14's (xnu-4903), as libRecaulkSystem.dylib's mmap drops it
 * (src/overrides/mmap_jit.c), so a program linking both behaves alike: xnu-2422's vm_map_enter allows one MAP_JIT
 * region per process (map->jit_entry_exists) and refuses every later one, which .NET's JIT asks for many of. On
 * 10.14 and later MAP_JIT is kept, and takes a random address, so it never takes the hint path.
 *
 * The system's mmap is done here, as libsystem_kernel's mmap does it, never by looking that one up: dlopen and
 * dlsym take dyld's lock, and an allocator that calls mmap while holding its own lock would deadlock against a
 * thread in dlopen that allocates. platform: measured on 10.9.5 (otool -tV of libsystem_kernel's _mmap): EINVAL
 * without a system call for an offset inside a page, for neither MAP_SHARED nor MAP_PRIVATE (MAP_ANON included: no
 * allowance), and for a zero length; then __mmap, the system call; then __syscall_logger, malloc stack logging's
 * hook, if set (weak here: a macOS without it leaves it NULL). errno is set only on failure.
 *
 * mmap is a 10.9 export, so here it is weak and hidden (build/image-local-shadows.txt): it binds only inside the
 * image that links librecaulk.a, and yields to the public one src/overrides/mmap_jit.c gives libRecaulkSystem.dylib.
 * No header renames it: the SDK declares mmap with an asm label of its own (__DARWIN_ALIAS), which a second label
 * would conflict with, so a program reaches it by link order, as clang22's configuration gives it (librecaulk.a
 * before libSystem).
 */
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

extern void *__mmap(void *addr, size_t len, int prot, int flags, int fd, off_t offset);
extern void (*__syscall_logger)(uint32_t type, uintptr_t arg1, uintptr_t arg2, uintptr_t arg3, uintptr_t result,
                                uint32_t frames_to_skip) __attribute__((weak_import));

/* libsystem_kernel's mmap, from its 10.9.5 code (above) */
static void *system_mmap(void *addr, size_t len, int prot, int flags, int fd, off_t offset) {
    if ((offset & HINT_PAGE_MASK) || !(flags & (MAP_SHARED | MAP_PRIVATE)) || !len) {
        errno = EINVAL;
        return MAP_FAILED;
    }
    void *p = __mmap(addr, len, prot, flags, fd, offset);
    if (&__syscall_logger && __syscall_logger) {
        /* stack_logging_type_vm_allocate | stack_logging_type_mapped_file_or_shared_mem, or for an anonymous mapping
           the VM tag the descriptor carries with stack_logging_type_vm_allocate, as libsystem_kernel passes them */
        uint32_t type = (flags & MAP_ANON) ? (((uint32_t)fd & 0xff000000u) | 0x10) : 0x90;
        __syscall_logger(type, (uintptr_t)mach_task_self(), (uintptr_t)len, 0, (uintptr_t)p, 0);
    }
    return p;
}

/* platform: xnu-4903 (macOS 10.14) knows MAP_JIT as a flag any number of mappings may carry */
static int strips_map_jit(void) {
    static int known = -1;
    int k = __atomic_load_n(&known, __ATOMIC_RELAXED);
    if (k < 0) {
        int major = recaulk_xnu_major();
        k = major > 0 && major < 4903;
        __atomic_store_n(&known, k, __ATOMIC_RELAXED);
    }
    return k;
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
    if ((flags & MAP_JIT) && strips_map_jit()) flags &= ~MAP_JIT;
    if (addr && len && !(flags & (MAP_FIXED | MAP_JIT)) && ignores_first_hole_hint()) {
        mach_vm_address_t at = ((mach_vm_address_t)(uintptr_t)addr + HINT_PAGE_MASK) & ~(mach_vm_address_t)HINT_PAGE_MASK;
        mach_vm_size_t size = ((mach_vm_size_t)len + HINT_PAGE_MASK) & ~(mach_vm_size_t)HINT_PAGE_MASK;
        if (at >= (uintptr_t)addr && size >= len && at + size > at
            && mach_vm_allocate(mach_task_self(), &at, size, VM_FLAGS_FIXED) == KERN_SUCCESS) {
            int saved = errno;
            void *p = system_mmap((void *)(uintptr_t)at, len, prot, flags | MAP_FIXED, fd, offset);
            if (p != MAP_FAILED) return p;
            (void)mach_vm_deallocate(mach_task_self(), at, size);
            errno = saved;
        }
    }
    return system_mmap(addr, len, prot, flags, fd, offset);
}

__attribute__((weak, visibility("hidden"))) void *recaulk_mmap(void *, size_t, int, int, int, off_t) __asm("_mmap");
__attribute__((weak, visibility("hidden"))) void *recaulk_mmap(void *addr, size_t len, int prot, int flags, int fd,
                                                              off_t offset) {
    return __recaulk_mmap(addr, len, prot, flags, fd, offset);
}
