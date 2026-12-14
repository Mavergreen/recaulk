/* NSView's willOpenMenu:withEvent: and didCloseMenu:withEvent: (10.11), as one schema-2 group behind its own root,
 * ___recaulk_objc_activate_view_menu. Each is a no-op, as NSView's own are on 10.11, so an override's
 * [super willOpenMenu:menu withEvent:event] returns. 10.9's AppKit never sends them. The root registers with the
 * runtime's C API only, in the one shape Drydock's verifier follows (README.md "Objective-C methods"): literal names,
 * every member looked up before any is added. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

void __recaulk_objc_view_will_open_menu(NSView *self, SEL _cmd, NSMenu *menu, NSEvent *event) {
    (void)self;
    (void)_cmd;
    (void)menu;
    (void)event;
}
void __recaulk_objc_view_did_close_menu(NSView *self, SEL _cmd, NSMenu *menu, NSEvent *event) {
    (void)self;
    (void)_cmd;
    (void)menu;
    (void)event;
}

__attribute__((noinline)) void __recaulk_objc_activate_view_menu(void) {
    Class cls = objc_getClass(RECAULK_VIEW_WILL_OPEN_MENU_CLASS);
    if (!cls) return;
    SEL will_open = sel_registerName(RECAULK_VIEW_WILL_OPEN_MENU_SELECTOR);
    SEL did_close = sel_registerName(RECAULK_VIEW_DID_CLOSE_MENU_SELECTOR);
    if (class_getInstanceMethod(cls, will_open) || class_getInstanceMethod(cls, did_close)) return;
    if (class_addMethod(cls, will_open, (IMP)__recaulk_objc_view_will_open_menu, RECAULK_VIEW_WILL_OPEN_MENU_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(cls, did_close, (IMP)__recaulk_objc_view_did_close_menu, RECAULK_VIEW_DID_CLOSE_MENU_ENCODING))
        __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_view_menu();
    __recaulk_objc_pin_if_added();
}
