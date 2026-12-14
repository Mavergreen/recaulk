/* -[NSApplication effectiveAppearance] (10.14, MacOSX11.3.sdk NSApplication.h), as one schema-2 group behind its
 * own root, ___recaulk_objc_activate_appearance. 10.9 draws every application in Aqua, its one appearance for windows
 * (NSAppearance.h: NSAppearanceNameAqua, 10.9), and an application has no appearance of its own to set (10.14's
 * -appearance), so the application's effective appearance is always Aqua. The root registers with the runtime's C API only, in the one shape Drydock's verifier follows (README.md
 * "Objective-C methods"): literal names, every member looked up before any is added. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

NSAppearance *__recaulk_objc_application_effective_appearance(NSApplication *self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSAppearance appearanceNamed:NSAppearanceNameAqua];
}

__attribute__((noinline)) void __recaulk_objc_activate_appearance(void) {
    Class cls = objc_getClass(RECAULK_APPLICATION_EFFECTIVE_APPEARANCE_CLASS);
    if (!cls) return;
    SEL s0 = sel_registerName(RECAULK_APPLICATION_EFFECTIVE_APPEARANCE_SELECTOR);
    if (class_getInstanceMethod(cls, s0)) return;
    if (class_addMethod(cls, s0, (IMP)__recaulk_objc_application_effective_appearance, RECAULK_APPLICATION_EFFECTIVE_APPEARANCE_ENCODING))
        __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_appearance();
    __recaulk_objc_pin_if_added();
}
