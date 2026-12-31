/* spec: README.md "Objective-C methods" -- expose the whole display on Mavericks. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

NSEdgeInsets __recaulk_objc_screen_safe_area(NSScreen *self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return (NSEdgeInsets){0};
}

__attribute__((noinline)) void __recaulk_objc_activate_screen_safe_area(void) {
    Class cls = objc_getClass(RECAULK_SCREEN_SAFE_AREA_CLASS);
    if (!cls) return;
    SEL insets = sel_registerName(RECAULK_SCREEN_SAFE_AREA_SELECTOR);
    if (class_getInstanceMethod(cls, insets)) return;
    if (class_addMethod(cls, insets, (IMP)__recaulk_objc_screen_safe_area, RECAULK_SCREEN_SAFE_AREA_ENCODING))
        __recaulk_objc_added = 1;
}

__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_screen_safe_area();
    __recaulk_objc_pin_if_added();
}
