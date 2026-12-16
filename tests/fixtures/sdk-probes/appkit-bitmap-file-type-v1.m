#import <AppKit/AppKit.h>
_Static_assert(NSBitmapImageFileTypePNG == 4, "PNG file type");
NSBitmapImageFileType probe(void) { return NSBitmapImageFileTypePNG; }
