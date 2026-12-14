#define RECAULK_OBJC_PROVIDER_application_windows 1
#import <AppKit/AppKit.h>
void probe(NSApplication *app) {
    [app enumerateWindowsWithOptions:NSWindowListOrderedFrontToBack usingBlock:^(NSWindow *window, BOOL *stop) {
        if ([window isKeyWindow]) *stop = YES;
    }];
}
