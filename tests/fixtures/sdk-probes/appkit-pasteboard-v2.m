#import <AppKit/AppKit.h>
void probe(id<NSPasteboardTypeOwner> owner, NSPasteboard *pb) {
    NSPasteboardType t = NSPasteboardTypeString;
    [owner pasteboard:pb provideDataForType:t];
    if ([owner respondsToSelector:@selector(pasteboardChangedOwner:)])
        [owner pasteboardChangedOwner:pb];
}
