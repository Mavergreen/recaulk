#include <CoreVideo/CVBuffer.h>

/* spec: README.md "Framework values" -- keep an owned snapshot after the buffer changes. */
CFDictionaryRef CVBufferCopyAttachments(CVBufferRef buffer, CVAttachmentMode mode) {
    if (!buffer) return NULL;
    CFDictionaryRef values = CVBufferGetAttachments(buffer, mode);
    return values ? CFDictionaryCreateCopy(NULL, values) : NULL;
}
