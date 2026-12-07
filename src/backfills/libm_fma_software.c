/* spec: README.md "Floating point" -- fma's software path, correctly rounded with no CPU-feature probe and no
 * instruction past SSE2. fma (libm_fma.c) calls it where the CPU has no FMA; <math.h> names it directly under
 * RECAULK_NO_CPU_DISPATCH, for a program that must carry no CPU dispatch (avxemu, which emulates the FMA
 * instruction and refuses one in its own code). */
#include <fenv.h>
#include <stdint.h>
#include "libm_exact.h"
#pragma STDC FENV_ACCESS ON
double __recaulk_fma_software(double a, double b, double c);
/* Boldo and Melquiond, "Emulation of FMA and correctly rounded sums: proved algorithms using rounding
 * to odd", IEEE Trans. Computers 57(4), 2008: rounded to odd at 64 bits, then to 53. */
double __recaulk_fma_software(double a, double b, double c) {
    if (!__builtin_isfinite(a) || !__builtin_isfinite(b) || !__builtin_isfinite(c)) {
        if (__builtin_isnan(a) || __builtin_isnan(b)) return a * b + c;
        if (__builtin_isnan(c) || (__builtin_isfinite(a) && __builtin_isfinite(b))) return c + c;
        return a * b + c;
    }
    if (a == 0 || b == 0) return a * b + c;
    if (c == 0) return a * b;
    struct recaulk_exact r;
    if (!__recaulk_libm_exact_sum(__recaulk_libm_from_double(a), __recaulk_libm_from_double(b),
                                  __recaulk_libm_from_double(c), &r))
        return __recaulk_libm_rounding() == RECAULK_DOWNWARD ? -0.0 : 0.0;
    int l, inexact;
    uint64_t q = __recaulk_libm_round64(&r, -(1 << 20), RECAULK_TO_ODD, &l, &inexact);
    union recaulk_ld80 v;
    v.v = 0;
    v.p.m = q;
    v.p.se = (uint16_t)(r.neg << 15 | (l + 63 + 16383));
    return (double)v.v;
}
