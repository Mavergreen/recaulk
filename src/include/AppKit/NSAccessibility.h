#ifndef RECAULK_APPKIT_NSACCESSIBILITY_H
#define RECAULK_APPKIT_NSACCESSIBILITY_H

#include_next <AppKit/NSAccessibility.h>

/* spec: MacOSX11.3.sdk NSAccessibility.h -- the notification name is available from 10.10. */
#if !defined(__MAC_OS_X_VERSION_MAX_ALLOWED) || __MAC_OS_X_VERSION_MAX_ALLOWED < 101000
APPKIT_EXTERN NSString *const NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification;
@class NSView;
APPKIT_EXTERN NSRect NSAccessibilityFrameInView(NSView *view, NSRect frame);
#endif

#endif
