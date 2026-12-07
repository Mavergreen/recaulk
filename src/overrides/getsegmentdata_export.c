/*
 * getsegmentdata, public, for libRecaulkSystem.dylib -- Recaulk's own (src/backfills/getsegmentdata.c): modern
 * libmacho's answer, NULL with its 4 GB size for __PAGEZERO. In the dylib this replaces the weak hidden copy
 * librecaulk.a keeps for the image that links it.
 */
#include <mach-o/loader.h>
#include <stdint.h>

#ifndef __LP64__
/* platform: README.md "Fixes to functions 10.9 has" -- the 32-bit getsegmentdata has the same defect, unfixed:
   Recaulk builds no i386 */
#error "getsegmentdata's fix is LP64 only"
#endif

uint8_t *__recaulk_getsegmentdata(const struct mach_header_64 *mhp, const char *segname, unsigned long *size);

uint8_t *recaulk_export_getsegmentdata(const struct mach_header_64 *, const char *, unsigned long *) __asm("_getsegmentdata");
uint8_t *recaulk_export_getsegmentdata(const struct mach_header_64 *mhp, const char *segname, unsigned long *size) {
    return __recaulk_getsegmentdata(mhp, segname, size);
}
