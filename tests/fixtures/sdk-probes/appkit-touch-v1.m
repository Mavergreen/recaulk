#define RECAULK_OBJC_PROVIDER_touch 1
#import <AppKit/AppKit.h>
int probe(NSTouch *touch) { return [touch type] == NSTouchTypeDirect ? 0 : touch.type == NSTouchTypeIndirect; }
