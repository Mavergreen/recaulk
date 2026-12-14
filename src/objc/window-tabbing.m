/* +[NSWindow allowsAutomaticWindowTabbing] and +setAllowsAutomaticWindowTabbing: (10.12, MacOSX11.3.sdk NSWindow.h),
 * as one schema-2 group behind its own root, ___recaulk_objc_activate_window_tabbing. 10.9 has no window tabs, so no
 * window is ever tabbed automatically: the class reads NO, as it behaves, and the setter accepts either value and
 * changes nothing. Neither body sends a message. The root registers with the runtime's C API only, in the one shape Drydock's verifier follows (README.md
 * "Objective-C methods"): literal names, every member looked up before any is added. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

BOOL __recaulk_objc_window_allows_automatic_tabbing(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return NO;
}
void __recaulk_objc_window_set_allows_automatic_tabbing(Class self, SEL _cmd, BOOL allows) {
    (void)self;
    (void)_cmd;
    (void)allows;
}

__attribute__((noinline)) void __recaulk_objc_activate_window_tabbing(void) {
    Class cls = objc_getClass(RECAULK_WINDOW_ALLOWS_TABBING_CLASS);
    if (!cls) return;
    SEL s0 = sel_registerName(RECAULK_WINDOW_ALLOWS_TABBING_SELECTOR);
    SEL s1 = sel_registerName(RECAULK_WINDOW_SET_ALLOWS_TABBING_SELECTOR);
    if (class_getClassMethod(cls, s0) || class_getClassMethod(cls, s1)) return;
    Class meta = object_getClass(cls);
    if (class_addMethod(meta, s0, (IMP)__recaulk_objc_window_allows_automatic_tabbing, RECAULK_WINDOW_ALLOWS_TABBING_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s1, (IMP)__recaulk_objc_window_set_allows_automatic_tabbing, RECAULK_WINDOW_SET_ALLOWS_TABBING_ENCODING))
        __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_window_tabbing();
    __recaulk_objc_pin_if_added();
}
