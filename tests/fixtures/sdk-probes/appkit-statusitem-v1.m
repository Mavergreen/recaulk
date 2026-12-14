// reject: NSRect rejectBounds(NSStatusItem *item) { return item.button.bounds; }
// reject: void rejectClick(NSStatusItem *item) { [item.button performClick:nil]; }
// reject: void rejectClass(void) { (void)[NSStatusBarButton class]; }
#define RECAULK_OBJC_PROVIDER_status_item 1
#import <AppKit/AppKit.h>
void probe(NSStatusItem *item, NSImage *image) {
    item.button.toolTip = @"tip";
    item.button.image = image;
    item.button.title = item.button.toolTip;
}
