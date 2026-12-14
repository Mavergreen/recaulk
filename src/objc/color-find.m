/* +[NSColor findHighlightColor] (10.13, MacOSX11.3.sdk NSColor.h: "Background color of find indicators"), as one
 * schema-2 group behind its own root, ___recaulk_objc_activate_color_find: the yellow 10.9 highlights a find in. The root registers with the runtime's C API only, in the one shape Drydock's verifier follows (README.md
 * "Objective-C methods"): literal names, every member looked up before any is added. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

/* platform: 10.9 draws its find indicator (NSTextFinder's bubble) yellow */
NSColor *__recaulk_objc_color_find_highlight_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor yellowColor];
}

__attribute__((noinline)) void __recaulk_objc_activate_color_find(void) {
    Class cls = objc_getClass(RECAULK_COLOR_FIND_HIGHLIGHT_CLASS);
    if (!cls) return;
    SEL s0 = sel_registerName(RECAULK_COLOR_FIND_HIGHLIGHT_SELECTOR);
    if (class_getClassMethod(cls, s0)) return;
    Class meta = object_getClass(cls);
    if (class_addMethod(meta, s0, (IMP)__recaulk_objc_color_find_highlight_color, RECAULK_COLOR_FIND_HIGHLIGHT_ENCODING))
        __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_color_find();
    __recaulk_objc_pin_if_added();
}
