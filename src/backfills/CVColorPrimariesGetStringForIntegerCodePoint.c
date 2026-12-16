#include <CoreVideo/CVImageBuffer.h>
#include "cv_color_code.h"

/* spec: PROVENANCE.md "CoreVideo color metadata" */
CFStringRef CVColorPrimariesGetStringForIntegerCodePoint(int code) {
    switch (code) {
    case 0: case 2: return NULL;
    case 1: return kCVImageBufferColorPrimaries_ITU_R_709_2;
    case 5: return kCVImageBufferColorPrimaries_EBU_3213;
    case 6: return kCVImageBufferColorPrimaries_SMPTE_C;
    case 9: return kCVImageBufferColorPrimaries_ITU_R_2020;
    case 11: return CFSTR("DCI_P3");
    case 12: return CFSTR("P3_D65");
    case 22: return kCVImageBufferColorPrimaries_P22;
    default: return cv_color_code(CFSTR("ColorPrimaries#%d"), code);
    }
}
