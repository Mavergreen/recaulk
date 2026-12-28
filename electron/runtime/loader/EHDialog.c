#include "EHRefusal.h"

#include <CoreFoundation/CoreFoundation.h>

// platform: CoreFoundation shows this from another process, so the loader needs no AppKit. That 10.9 shows it, and that it
//           returns at once where nobody is logged in, is UNVERIFIED until a guest run
void EHDialog(const char *message) {
    CFStringRef text = CFStringCreateWithCString(NULL, message, kCFStringEncodingUTF8);
    CFOptionFlags answer;
    if (!text) return;
    CFUserNotificationDisplayAlert(300, kCFUserNotificationStopAlertLevel, NULL, NULL, NULL, CFSTR("This app can’t be opened."),
                                   text, CFSTR("OK"), NULL, NULL, &answer);
    CFRelease(text);
}
