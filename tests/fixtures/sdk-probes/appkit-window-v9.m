#define RECAULK_OBJC_PROVIDER_window_title 1
#define RECAULK_OBJC_PROVIDER_window_toolbar_style 1
#define RECAULK_OBJC_PROVIDER_window_drag 1
#define RECAULK_OBJC_PROVIDER_window_tabbing 1
#define RECAULK_OBJC_PROVIDER_main 1
#import <AppKit/AppKit.h>
void probe(NSWindow *window, NSEvent *event) {
    window.titleVisibility = NSWindowTitleHidden;
    window.toolbarStyle = NSWindowToolbarStyleUnified;
    [window performWindowDragWithEvent:event];
    [NSWindow setAllowsAutomaticWindowTabbing:![NSWindow allowsAutomaticWindowTabbing]];
}
