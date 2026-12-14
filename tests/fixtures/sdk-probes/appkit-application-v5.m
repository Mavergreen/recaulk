#define RECAULK_OBJC_PROVIDER_application_windows 1
#define RECAULK_OBJC_PROVIDER_appearance 1
#import <AppKit/AppKit.h>
BOOL probe(NSApplication *app) {
    return [app effectiveAppearance] == [NSAppearance appearanceNamed:NSAppearanceNameAqua];
}
