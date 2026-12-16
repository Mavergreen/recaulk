#ifndef RECAULK_CV_COLOR_CODE_H
#define RECAULK_CV_COLOR_CODE_H
#include <CoreFoundation/CoreFoundation.h>

/* Get functions return borrowed strings. Avoid a permanent cache indexed by arbitrary integers. */
static inline CFStringRef cv_color_code(CFStringRef format, int code) {
    CFStringRef value = CFStringCreateWithFormat(NULL, NULL, format, code);
    return value ? (CFStringRef)CFAutorelease(value) : NULL;
}
#endif
