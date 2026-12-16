#ifndef RECAULK_COREVIDEO_CVBUFFER_H
#define RECAULK_COREVIDEO_CVBUFFER_H

#include_next <CoreVideo/CVBuffer.h>

/* spec: MacOSX26.1.sdk CVBuffer.h -- available starting with macOS 12. */
#if !defined(__MAC_OS_X_VERSION_MAX_ALLOWED) || __MAC_OS_X_VERSION_MAX_ALLOWED < 120000
CF_EXTERN_C_BEGIN
CV_EXPORT CFDictionaryRef CF_RETURNS_RETAINED CVBufferCopyAttachments(CVBufferRef buffer, CVAttachmentMode mode);
CF_EXTERN_C_END
#endif

#endif
