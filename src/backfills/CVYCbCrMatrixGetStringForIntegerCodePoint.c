#include <CoreVideo/CVImageBuffer.h>
#include "cv_color_code.h"

/* spec: PROVENANCE.md "CoreVideo color metadata" */
CFStringRef CVYCbCrMatrixGetStringForIntegerCodePoint(int code) {
    switch (code) {
    case 0: case 2: return NULL;
    case 1: return kCVImageBufferYCbCrMatrix_ITU_R_709_2;
    case 6: return kCVImageBufferYCbCrMatrix_ITU_R_601_4;
    case 7: return kCVImageBufferYCbCrMatrix_SMPTE_240M_1995;
    case 9: return kCVImageBufferYCbCrMatrix_ITU_R_2020;
    case 14: return CFSTR("ITU_R_2100_ICtCp");
    case 15: return CFSTR("IPT_C2");
    case 248: return CFSTR("IPT");
    default: return cv_color_code(CFSTR("YCbCrMatrix#%d"), code);
    }
}
