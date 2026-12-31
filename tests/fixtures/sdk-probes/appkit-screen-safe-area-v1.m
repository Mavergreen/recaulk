#define RECAULK_OBJC_PROVIDER_screen_safe_area 1
#import <AppKit/NSScreen.h>
NSEdgeInsets probe(NSScreen *screen) { return screen.safeAreaInsets; }
