/* spec: README.md "Fixes to functions 10.9 has" -- declared before 10.9's own declaration, so a program built
   from source calls Recaulk's fix whatever its link order (a -lc ahead of librecaulk.a names libSystem, whose
   copy would otherwise bind first). Not inside Recaulk, whose own sources define the 10.9 name. */
#ifndef RECAULK_NAMES_GETSECT_H
#define RECAULK_NAMES_GETSECT_H
/* platform: LP64 only -- the 32-bit getsegmentdata has the same defect, unfixed: Recaulk builds no i386
   (README.md "Fixes to functions 10.9 has") */
#if !defined(__RECAULK_SOURCE__) && defined(__LP64__)
/* platform: the 10.9 and 11.3 SDKs both declare the LP64 getsegmentdata over these, in mach-o/getsect.h */
#include <stdint.h>
#include <mach-o/loader.h>
#ifdef __cplusplus
extern "C" {
#endif
uint8_t *getsegmentdata(const struct mach_header_64 *, const char *, unsigned long *) __asm("___recaulk_getsegmentdata");
#ifdef __cplusplus
}
#endif
#endif
#endif
