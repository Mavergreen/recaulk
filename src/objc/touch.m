/* -[NSTouch type] (10.12.2, MacOSX11.3.sdk NSTouch.h: NSTouchTypeDirect 0, NSTouchTypeIndirect 1), as one schema-2
 * group behind its own root, ___recaulk_objc_activate_touch. A 10.9 NSTouch is always a trackpad's, so the answer is
 * always NSTouchTypeIndirect; a direct touch (a Touch Bar's) comes only from 10.12.2's own NSTouch. The body sends no
 * message. The root registers with the runtime's C API only, in the one shape Drydock's verifier follows (README.md
 * "Objective-C methods"): literal names, every member looked up before any is added. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

NSInteger __recaulk_objc_touch_type(NSTouch *self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return 1; /* NSTouchTypeIndirect */
}

__attribute__((noinline)) void __recaulk_objc_activate_touch(void) {
    Class cls = objc_getClass(RECAULK_TOUCH_TYPE_CLASS);
    if (!cls) return;
    SEL type = sel_registerName(RECAULK_TOUCH_TYPE_SELECTOR);
    if (class_getInstanceMethod(cls, type)) return;
    if (class_addMethod(cls, type, (IMP)__recaulk_objc_touch_type, RECAULK_TOUCH_TYPE_ENCODING))
        __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_touch();
    __recaulk_objc_pin_if_added();
}
