#import <AppKit/AppKit.h>
NSPasteboardType probe(NSPasteboard *pb) {
    NSPasteboardType t = NSPasteboardTypeString;
    return [pb availableTypeFromArray:@[t]];
}
