/* -[NSWindow toolbarStyle] and -setToolbarStyle: (11.0, MacOSX11.3.sdk NSWindow.h: NSWindowToolbarStyleAutomatic 0,
 * Expanded 1, Preference 2, Unified 3, UnifiedCompact 4), as one schema-2 group behind its own root,
 * ___recaulk_objc_activate_window_toolbar_style. 10.9 draws a window's toolbar one way, below the title bar (11.0's
 * NSWindowToolbarStyleExpanded), so the window reads that, as it looks, and the setter accepts any style and changes
 * nothing. Neither body sends a message. The root registers with the runtime's C API only, in the one shape Drydock's verifier follows (README.md
 * "Objective-C methods"): literal names, every member looked up before any is added. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

NSInteger __recaulk_objc_window_toolbar_style(NSWindow *self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return 1; /* NSWindowToolbarStyleExpanded */
}
void __recaulk_objc_window_set_toolbar_style(NSWindow *self, SEL _cmd, NSInteger style) {
    (void)self;
    (void)_cmd;
    (void)style;
}

__attribute__((noinline)) void __recaulk_objc_activate_window_toolbar_style(void) {
    Class cls = objc_getClass(RECAULK_WINDOW_TOOLBAR_STYLE_CLASS);
    if (!cls) return;
    SEL s0 = sel_registerName(RECAULK_WINDOW_TOOLBAR_STYLE_SELECTOR);
    SEL s1 = sel_registerName(RECAULK_WINDOW_SET_TOOLBAR_STYLE_SELECTOR);
    if (class_getInstanceMethod(cls, s0) || class_getInstanceMethod(cls, s1)) return;
    if (class_addMethod(cls, s0, (IMP)__recaulk_objc_window_toolbar_style, RECAULK_WINDOW_TOOLBAR_STYLE_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(cls, s1, (IMP)__recaulk_objc_window_set_toolbar_style, RECAULK_WINDOW_SET_TOOLBAR_STYLE_ENCODING))
        __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_window_toolbar_style();
    __recaulk_objc_pin_if_added();
}
