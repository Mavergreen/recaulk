#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <assert.h>
#include <string.h>

@interface NSScreen (AreaTest)
- (NSEdgeInsets)safeAreaInsets;
@end

#ifdef OWN_AREA
@implementation NSScreen (AreaTest)
- (NSEdgeInsets)safeAreaInsets { return NSEdgeInsetsMake(1, 2, 3, 4); }
@end
#endif

int main(void) {
    @autoreleasepool {
        Method m = class_getInstanceMethod([NSScreen class], @selector(safeAreaInsets));
#ifdef UNROOTED
        assert(!m);
#else
        assert(m && !strcmp(method_getTypeEncoding(m), "{?=dddd}16@0:8"));
        NSScreen *screen = [NSScreen mainScreen];
        assert(screen);
        NSEdgeInsets e = [screen safeAreaInsets];
#ifdef OWN_AREA
        assert(e.top == 1 && e.left == 2 && e.bottom == 3 && e.right == 4);
#else
        assert(e.top == 0 && e.left == 0 && e.bottom == 0 && e.right == 0);
#endif
#endif
    }
    return 0;
}
