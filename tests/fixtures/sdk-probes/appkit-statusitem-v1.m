#define RECAULK_OBJC_PROVIDER_status_item 1
#import <AppKit/AppKit.h>
void probe(NSStatusItem *item, NSImage *image) {
    item.button.toolTip = @"tip";
    item.button.image = image;
}
