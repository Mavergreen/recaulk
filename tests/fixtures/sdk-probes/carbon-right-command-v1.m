#import <Carbon/Carbon.h>
_Static_assert(kVK_RightCommand == 0x36, "right Command key");
UInt16 probe(void) { return kVK_RightCommand; }
