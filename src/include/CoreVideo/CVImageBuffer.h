#ifndef RECAULK_COREVIDEO_CVIMAGEBUFFER_H
#define RECAULK_COREVIDEO_CVIMAGEBUFFER_H

#include_next <CoreVideo/CVImageBuffer.h>
#include <CoreVideo/CVBase.h>

/* spec: MacOSX11.3.sdk CoreVideo/CVImageBuffer.h */
CF_EXTERN_C_BEGIN
#if !defined(__MAC_OS_X_VERSION_MAX_ALLOWED) || __MAC_OS_X_VERSION_MAX_ALLOWED < 101100
CV_EXPORT const CFStringRef kCVImageBufferColorPrimaries_ITU_R_2020;
CV_EXPORT const CFStringRef kCVImageBufferTransferFunction_ITU_R_2020;
CV_EXPORT const CFStringRef kCVImageBufferYCbCrMatrix_ITU_R_2020;
#endif
#if !defined(__MAC_OS_X_VERSION_MAX_ALLOWED) || __MAC_OS_X_VERSION_MAX_ALLOWED < 101200
CV_EXPORT const CFStringRef kCVImageBufferTransferFunction_SMPTE_ST_428_1;
#endif
#if !defined(__MAC_OS_X_VERSION_MAX_ALLOWED) || __MAC_OS_X_VERSION_MAX_ALLOWED < 101300
CV_EXPORT const CFStringRef kCVImageBufferTransferFunction_ITU_R_2100_HLG;
CV_EXPORT const CFStringRef kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ;
CV_EXPORT CFStringRef CVColorPrimariesGetStringForIntegerCodePoint(int code);
CV_EXPORT CFStringRef CVTransferFunctionGetStringForIntegerCodePoint(int code);
CV_EXPORT CFStringRef CVYCbCrMatrixGetStringForIntegerCodePoint(int code);
#endif
CF_EXTERN_C_END

#endif
