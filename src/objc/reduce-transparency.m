/* -[NSWorkspace accessibilityDisplayShouldReduceTransparency] (10.10, MacOSX11.3.sdk NSAccessibility.h), as one
 * schema-2 group behind its own root, ___recaulk_objc_activate_reduce_transparency. platform: 10.9 has no reduce
 * transparency setting (Accessibility's Display pane gained it in 10.10, with the translucent windows it turns off),
 * and 10.9 draws no translucent window background, so the answer is NO, as the windows look. The body sends no
 * message. The root registers with the runtime's C API only, in the one shape Drydock's verifier follows (README.md
 * "Objective-C methods"): literal names, every member looked up before any is added. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

BOOL __recaulk_objc_workspace_should_reduce_transparency(NSWorkspace *self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return NO;
}

__attribute__((noinline)) void __recaulk_objc_activate_reduce_transparency(void) {
    Class cls = objc_getClass(RECAULK_WORKSPACE_REDUCE_TRANSPARENCY_CLASS);
    if (!cls) return;
    SEL s0 = sel_registerName(RECAULK_WORKSPACE_REDUCE_TRANSPARENCY_SELECTOR);
    if (class_getInstanceMethod(cls, s0)) return;
    if (class_addMethod(cls, s0, (IMP)__recaulk_objc_workspace_should_reduce_transparency, RECAULK_WORKSPACE_REDUCE_TRANSPARENCY_ENCODING))
        __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_reduce_transparency();
    __recaulk_objc_pin_if_added();
}
