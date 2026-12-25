#include <CommonCrypto/_recaulk_macports_CommonRandom.h>
#ifndef RECAULK_COMMONCRYPTO_COMMONRANDOM_H
#define RECAULK_COMMONCRYPTO_COMMONRANDOM_H
/* spec: the 11.3 SDK's CommonCrypto/CommonRandom.h, which 10.9's SDK lacks; README.md "Declarations". MacPorts'
   copy, included above, gives CCRNGStatus, and declares CCRandomGenerateBytes only under its own opt-in name
   (_MACPORTS_LEGACY_ALLOW_INSECURE_CCRANDOM), which this redeclaration keeps. */
#include <sys/types.h>
#ifdef __cplusplus
extern "C" {
#endif
CCRNGStatus CCRandomGenerateBytes(void *bytes, size_t count);
#ifdef __cplusplus
}
#endif
#endif
