#include <CoreVideo/CVImageBuffer.h>
#include "cv_color_code.h"

/* spec: PROVENANCE.md "CoreVideo color metadata" */
CFStringRef CVTransferFunctionGetStringForIntegerCodePoint(int code) {
    switch (code) {
    case 0: case 2: return NULL;
    case 1: return kCVImageBufferTransferFunction_ITU_R_709_2;
    case 6: return kCVImageBufferTransferFunction_ITU_R_709_2;
    case 7: return kCVImageBufferTransferFunction_SMPTE_240M_1995;
    case 8: return CFSTR("Linear");
    case 13: return CFSTR("IEC_sRGB");
    case 14: return kCVImageBufferTransferFunction_ITU_R_709_2;
    case 15: return kCVImageBufferTransferFunction_ITU_R_709_2;
    case 16: return kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ;
    case 17: return kCVImageBufferTransferFunction_SMPTE_ST_428_1;
    case 18: return kCVImageBufferTransferFunction_ITU_R_2100_HLG;
    default: return cv_color_code(CFSTR("TransferFunction#%d"), code);
    }
}
