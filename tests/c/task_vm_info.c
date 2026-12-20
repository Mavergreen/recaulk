/* task_info(TASK_VM_INFO) answers phys_footprint, which 10.9's kernel does not count, for a caller that asks for it.
 *   task_vm_info fixed     every case below, through whichever task_info the program was linked to
 *   task_vm_info defect    10.9's own: a caller asking for the macOS 26.1 SDK's count gets 36 words back and no
 *                          phys_footprint; fails if it gets more
 * The layout is the macOS 26.1 SDK's struct task_vm_info, in 4-byte words: the 10.9 SDK's ends at word 36. */
#include <mach/mach.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static int failures;
#define CHECK(cond) do { if (!(cond)) { printf("FAIL line %d: %s\n", __LINE__, #cond); failures++; } } while (0)

#define REV0_COUNT 36
#define REV1_COUNT 38 /* + phys_footprint */
#define REV2_COUNT 42 /* + min_address, max_address */
#define PEAK_END 44 /* + ledger_phys_footprint_peak, the first of rev3's 42 words */
#define MODERN_COUNT 93 /* the macOS 26.1 SDK's TASK_VM_INFO_COUNT (rev7) */
#define SENTINEL 0xa5a5a5a5u

static uint64_t word64(const natural_t *w, int i) { uint64_t v; memcpy(&v, &w[i], sizeof v); return v; }
#define INTERNAL 12
#define INTERNAL_PEAK 14
#define COMPRESSED 30
#define PHYS_FOOTPRINT 36
#define LEDGER_PHYS_FOOTPRINT_PEAK 42

static kern_return_t ask(int flavor, natural_t *w, mach_msg_type_number_t *count) {
    for (int i = 0; i < 128; i++) w[i] = SENTINEL;
    return task_info(mach_task_self(), flavor, (task_info_t)w, count);
}

int main(int argc, char **argv) {
    natural_t w[128];
    mach_msg_type_number_t count;
    /* touch some memory, so internal is well above 0 */
    static char touched[8 << 20];
    memset(touched, 1, sizeof touched);

    if (argc > 1 && strcmp(argv[1], "defect") == 0) {
        count = MODERN_COUNT;
        kern_return_t kr = ask(TASK_VM_INFO, w, &count);
        if (kr == KERN_SUCCESS && count == REV0_COUNT && w[PHYS_FOOTPRINT] == SENTINEL) { printf("count %u\n", count); return 0; }
        printf("FAIL: 10.9's own answered kr=%d count=%u\n", kr, count);
        return 1;
    }

    int flavors[] = { TASK_VM_INFO, TASK_VM_INFO_PURGEABLE };
    for (int f = 0; f < 2; f++) {
        /* Bun's call: the whole modern count */
        count = MODERN_COUNT;
        CHECK(ask(flavors[f], w, &count) == KERN_SUCCESS);
        CHECK(count == REV1_COUNT);
        uint64_t footprint = word64(w, PHYS_FOOTPRINT);
        CHECK(footprint == word64(w, INTERNAL) + word64(w, COMPRESSED));
        CHECK(footprint >= sizeof touched);
        /* past the count it reports, the peak is filled for a caller that reads it anyway, as Bun does */
        uint64_t peak = word64(w, LEDGER_PHYS_FOOTPRINT_PEAK);
        CHECK(peak >= footprint);
        CHECK(peak >= word64(w, INTERNAL_PEAK));
        CHECK(peak == (footprint > word64(w, INTERNAL_PEAK) ? footprint : word64(w, INTERNAL_PEAK)));
        /* rev2's addresses are not made up */
        for (int i = REV1_COUNT; i < REV2_COUNT; i++) CHECK(w[i] == SENTINEL);
        for (int i = PEAK_END; i < 128; i++) CHECK(w[i] == SENTINEL);

        /* rev1 exactly: footprint, nothing past it */
        count = REV1_COUNT;
        CHECK(ask(flavors[f], w, &count) == KERN_SUCCESS);
        CHECK(count == REV1_COUNT);
        CHECK(word64(w, PHYS_FOOTPRINT) >= sizeof touched);
        for (int i = REV1_COUNT; i < 128; i++) CHECK(w[i] == SENTINEL);

        /* room for footprint but not the peak */
        count = PEAK_END - 1;
        CHECK(ask(flavors[f], w, &count) == KERN_SUCCESS);
        CHECK(count == REV1_COUNT);
        for (int i = REV1_COUNT; i < 128; i++) CHECK(w[i] == SENTINEL);

        /* the 10.9 SDK's count, and one word more: as the system answers */
        count = REV0_COUNT;
        CHECK(ask(flavors[f], w, &count) == KERN_SUCCESS);
        CHECK(count == REV0_COUNT);
        for (int i = REV0_COUNT; i < 128; i++) CHECK(w[i] == SENTINEL);
        count = REV0_COUNT + 1;
        CHECK(ask(flavors[f], w, &count) == KERN_SUCCESS);
        CHECK(count == REV0_COUNT);
        for (int i = REV0_COUNT; i < 128; i++) CHECK(w[i] == SENTINEL);

        /* too small: the system's refusal */
        count = REV0_COUNT - 1;
        CHECK(ask(flavors[f], w, &count) == KERN_INVALID_ARGUMENT);
    }

    /* another flavor is the system's */
    count = MACH_TASK_BASIC_INFO_COUNT + 8;
    CHECK(ask(MACH_TASK_BASIC_INFO, w, &count) == KERN_SUCCESS);
    CHECK(count == MACH_TASK_BASIC_INFO_COUNT);
    for (int i = MACH_TASK_BASIC_INFO_COUNT; i < 128; i++) CHECK(w[i] == SENTINEL);

    if (failures) return 1;
    count = MODERN_COUNT;
    ask(TASK_VM_INFO, w, &count);
    printf("phys_footprint %llu KB\n", (unsigned long long)(word64(w, PHYS_FOOTPRINT) >> 10));
    return 0;
}
