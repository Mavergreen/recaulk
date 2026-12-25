#include <_recaulk_macports_stdlib.h>
#ifndef RECAULK_STDLIB_H
#define RECAULK_STDLIB_H
#ifndef __ASSEMBLER__
#include <_macports_extras/sdkversion.h>
#include <MacportsLegacySupport.h>
/* BSD bounded decimal conversion, missing from the Mavericks SDK. */
#include <sys/cdefs.h>
__BEGIN_DECLS
long long strtonum(const char *, long long, long long, const char **);
__END_DECLS
/* spec: the 11.3 SDK's malloc/_malloc.h declares aligned_alloc where the language has it or __DARWIN_C_LEVEL is
   full. MacPorts' stdlib.h, included above, declares it itself under its own condition (the language has it, or
   _MACPORTS_LEGACY_ALLOW_ALIGNED_ALLOC asks, unless _ANSI_SOURCE or a strict _POSIX_C_SOURCE hides it), so this
   declares it only where the SDK's condition holds and MacPorts' does not. */
#if (defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L) || (defined(__cplusplus) && __cplusplus >= 201703L)
#define RECAULK_ALIGNED_ALLOC_LANGUAGE 1
#else
#define RECAULK_ALIGNED_ALLOC_LANGUAGE 0
#endif
#if defined(_MACPORTS_LEGACY_ALLOW_ALIGNED_ALLOC) && _MACPORTS_LEGACY_ALLOW_ALIGNED_ALLOC
#define RECAULK_ALIGNED_ALLOC_FORCED 1
#else
#define RECAULK_ALIGNED_ALLOC_FORCED 0
#endif
#if ((__MPLS_LIB_SUPPORT_ALIGNED_ALLOC__ && (RECAULK_ALIGNED_ALLOC_LANGUAGE || RECAULK_ALIGNED_ALLOC_FORCED)) || \
     (!RECAULK_ALIGNED_ALLOC_LANGUAGE && RECAULK_ALIGNED_ALLOC_FORCED)) && \
    !defined(_ANSI_SOURCE) && (!defined(_POSIX_C_SOURCE) || defined(_DARWIN_C_SOURCE))
#define RECAULK_ALIGNED_ALLOC_BY_MACPORTS 1
#else
#define RECAULK_ALIGNED_ALLOC_BY_MACPORTS 0
#endif
#if __MPLS_SDK_MAJOR < 101500 && !RECAULK_ALIGNED_ALLOC_BY_MACPORTS && \
    ((__DARWIN_C_LEVEL >= __DARWIN_C_FULL) || RECAULK_ALIGNED_ALLOC_LANGUAGE)
__BEGIN_DECLS
void *aligned_alloc(size_t __alignment, size_t __size);
__END_DECLS
#endif
#undef RECAULK_ALIGNED_ALLOC_LANGUAGE
#undef RECAULK_ALIGNED_ALLOC_FORCED
#undef RECAULK_ALIGNED_ALLOC_BY_MACPORTS
#endif
#endif
