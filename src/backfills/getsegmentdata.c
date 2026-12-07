/*
 * getsegmentdata as modern libmacho has it, where 10.9's answers for a segment listed before __TEXT with __TEXT's
 * address and size. README.md "Fixes to functions 10.9 has". JavaScriptCore's WTF lowestAccessibleAddress asks
 * for the main executable's __PAGEZERO and trusts the size only when the answer is NULL, so on 10.9 it refuses to
 * start ("it needs the lowest pages of the address space to be unmapped"): Claude Code 2.1.339.
 *
 * platform: cctools-1035.1.102 libmacho/getsecbyname.c getsegmentdata (LP64) -- walks the LC_SEGMENT_64 commands,
 * takes the slide from __TEXT when it reaches it, and answers vmaddr + slide and vmsize for the first segment whose
 * name matches over sizeof segname; none matches, NULL with *size untouched. So __PAGEZERO, before __TEXT, is NULL
 * with its 4 GB size. 10.9's (libmacho 845, cctools-845 getsecbyname.c) bases the address on the first segment
 * with fileoff 0 and sections, and when that segment comes after the match it answers with that segment's
 * address and size instead: measured on 10.9.5, mh and 0x3000 (__TEXT's) for __PAGEZERO. Every other segment of
 * a PIE, a non-PIE and a dylib, a 16-character name and a missing one, measured the same as modern's.
 *
 * getsegmentdata is a 10.9 export, so here it is weak and hidden (build/image-local-shadows.txt): it binds only
 * inside the image that links librecaulk.a, and yields to the public one src/overrides/getsegmentdata_export.c
 * gives libRecaulkSystem.dylib.
 */
#include <mach-o/loader.h>
#include <stdint.h>
#include <string.h>

#ifndef __LP64__
/* platform: README.md "Fixes to functions 10.9 has" -- the 32-bit getsegmentdata has the same defect, unfixed:
   Recaulk builds no i386 */
#error "getsegmentdata's fix is LP64 only"
#endif

uint8_t *__recaulk_getsegmentdata(const struct mach_header_64 *mhp, const char *segname, unsigned long *size);
uint8_t *__recaulk_getsegmentdata(const struct mach_header_64 *mhp, const char *segname, unsigned long *size) {
    /* spec: src/backfills/pthread_get_stacksize_np.c -- the walk stays inside sizeofcmds, and a command that would
       leave it answers NULL with *size untouched. That replaces only modern's read past the load commands, so no
       valid image sees a difference. */
    const char *p = (const char *)(mhp + 1), *end = p + mhp->sizeofcmds;
    intptr_t slide = 0;
    for (uint32_t i = 0; i < mhp->ncmds && p + sizeof(struct load_command) <= end; i++) {
        const struct load_command *lc = (const struct load_command *)(const void *)p;
        if (lc->cmdsize < sizeof *lc || lc->cmdsize > (size_t)(end - p)) return 0;
        if (lc->cmd == LC_SEGMENT_64 && lc->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64 *sgp = (const struct segment_command_64 *)(const void *)p;
            if (strcmp(sgp->segname, "__TEXT") == 0) slide = (intptr_t)((uintptr_t)mhp - sgp->vmaddr);
            if (strncmp(sgp->segname, segname, sizeof sgp->segname) == 0) {
                *size = sgp->vmsize;
                return (uint8_t *)(uintptr_t)(sgp->vmaddr + (uintptr_t)slide);
            }
        }
        p += lc->cmdsize;
    }
    return 0;
}

__attribute__((weak, visibility("hidden"))) uint8_t *recaulk_getsegmentdata(const struct mach_header_64 *, const char *,
    unsigned long *) __asm("_getsegmentdata");
__attribute__((weak, visibility("hidden"))) uint8_t *recaulk_getsegmentdata(const struct mach_header_64 *mhp,
    const char *segname, unsigned long *size) {
    return __recaulk_getsegmentdata(mhp, segname, size);
}
