#ifndef RECAULK_APPKIT_NSSPLITVIEW_H
#define RECAULK_APPKIT_NSSPLITVIEW_H

#include_next <AppKit/NSSplitView.h>

/* spec: README.md "AppKit data" */
#if !defined(__MAC_OS_X_VERSION_MAX_ALLOWED) || __MAC_OS_X_VERSION_MAX_ALLOWED < 101100
APPKIT_EXTERN const CGFloat NSSplitViewItemUnspecifiedDimension;
#endif

#endif
