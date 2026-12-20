/*
 * task_info, public, for libRecaulkSystem.dylib -- Recaulk's own: TASK_VM_INFO answers phys_footprint. README.md
 * "Memory footprint".
 *
 * platform: measured on 10.9.5 (xnu-2422.115.15), TASK_VM_INFO with the macOS 26.1 SDK's count (93 words) succeeds and returns 36, the 10.9
 * SDK's whole struct. A program built against a later SDK that reads phys_footprint without checking the count
 * reads 0: Bun's process.memoryUsage().rss and its crash report's "RSS: 0 KB | Peak: 0 KB". So when the kernel
 * stops at 36 words and the caller has room for phys_footprint, it is filled in as internal + compressed, the
 * anonymous memory the task has in RAM and in the compressor, and the count says 38. It approximates a later kernel's
 * ledger, which also counts IOKit mappings and page tables and leaves out volatile purgeable memory, so it can be
 * lower or higher than that kernel would report.
 *
 * When the caller has room for ledger_phys_footprint_peak, rev3's first field, it is filled in too, past the count:
 * a caller that checks the count never reads it, and one that reads it anyway, as Bun's getPeakRSS does, gets
 * max(phys_footprint, internal_peak), an estimate of the footprint's peak that is never below the
 * footprint. rev2's min_address and max_address,
 * between the two, are left as the caller had them.
 *
 * TASK_VM_INFO_PURGEABLE answers the same struct and gets the same. Every other flavor, a count the kernel answers
 * in full (a kernel that counts phys_footprint), and every failure are the system's. librecaulk.a has no copy: this
 * needs a constructor (below), which tests/rule-backfills-add-only.sh keeps out of librecaulk.a.
 */
#include <dlfcn.h>
#include <mach/mach.h>
#include <stdint.h>
#include <string.h>

/* struct task_vm_info, in natural_t words (the macOS 26.1 SDK's mach/task_info.h; the 10.9 SDK's ends at 36) */
#define VM_INFO_REV0_COUNT 36
#define VM_INFO_REV1_COUNT 38
#define INTERNAL 12
#define INTERNAL_PEAK 14
#define COMPRESSED 30
#define PHYS_FOOTPRINT 36
#define LEDGER_PHYS_FOOTPRINT_PEAK 42

typedef kern_return_t task_info_fn(task_name_t, task_flavor_t, task_info_t, mach_msg_type_number_t *);

static task_info_fn *system_task_info;

static task_info_fn *find_system(void) {
    task_info_fn *f = __atomic_load_n(&system_task_info, __ATOMIC_ACQUIRE);
    if (!f) {
        f = (task_info_fn *)dlsym(RTLD_NEXT, "task_info");
        __atomic_store_n(&system_task_info, f, __ATOMIC_RELEASE);
    }
    return f;
}

/* platform: an allocator may ask task_info while it holds its own lock, and dlsym takes dyld's, which a thread in
 * dlopen holds while it allocates: so the system's is found as the dylib loads, not on that first call */
__attribute__((constructor)) static void find_system_early(void) { (void)find_system(); }

static uint64_t get64(const natural_t *w, int i) { uint64_t v; memcpy(&v, &w[i], sizeof v); return v; }
static void put64(natural_t *w, int i, uint64_t v) { memcpy(&w[i], &v, sizeof v); }

kern_return_t recaulk_export_task_info(task_name_t, task_flavor_t, task_info_t, mach_msg_type_number_t *) __asm("_task_info");
kern_return_t recaulk_export_task_info(task_name_t task, task_flavor_t flavor, task_info_t info, mach_msg_type_number_t *count) {
    mach_msg_type_number_t room = count ? *count : 0;
    kern_return_t kr = find_system()(task, flavor, info, count);
    if (kr != KERN_SUCCESS || (flavor != TASK_VM_INFO && flavor != TASK_VM_INFO_PURGEABLE)
        || *count != VM_INFO_REV0_COUNT || room < VM_INFO_REV1_COUNT)
        return kr;
    natural_t *w = (natural_t *)info;
    uint64_t footprint = get64(w, INTERNAL) + get64(w, COMPRESSED);
    put64(w, PHYS_FOOTPRINT, footprint);
    *count = VM_INFO_REV1_COUNT;
    if (room >= LEDGER_PHYS_FOOTPRINT_PEAK + 2) {
        uint64_t peak = get64(w, INTERNAL_PEAK);
        put64(w, LEDGER_PHYS_FOOTPRINT_PEAK, footprint > peak ? footprint : peak);
    }
    return kr;
}
