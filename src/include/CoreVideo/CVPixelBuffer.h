#ifndef RECAULK_COREVIDEO_CVPIXELBUFFER_H
#define RECAULK_COREVIDEO_CVPIXELBUFFER_H

#include_next <CoreVideo/CVPixelBuffer.h>
#include <CoreVideo/CVBase.h>

/* spec: MacOSX11.3.sdk CoreVideo/CVPixelBuffer.h */
CF_EXTERN_C_BEGIN
#if !defined(__MAC_OS_X_VERSION_MAX_ALLOWED) || __MAC_OS_X_VERSION_MAX_ALLOWED < 101100
CV_EXPORT const CFStringRef kCVPixelBufferMetalCompatibilityKey;
#endif
CF_EXTERN_C_END

#endif
