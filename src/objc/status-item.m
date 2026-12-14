/* -[NSStatusItem button] (10.10, MacOSX11.3.sdk NSStatusItem.h), as one schema-2 group behind its own root,
 * ___recaulk_objc_activate_status_item. 10.9 has no NSStatusBarButton: the item draws itself and answers setToolTip:,
 * setImage:, setTitle:, setTarget:, setAction: and the rest, which later SDKs deprecate as methods that "simply
 * forward their calls onto the button property". So on 10.9 the item is its own button: item.button.toolTip = x is
 * [item setToolTip:x], and so for every message the item answers. A stand-in object would be a class made at run
 * time, which Drydock's analyzer refuses (runtime-class-creation). appkit-statusitem-v1 declares the property an
 * NSStatusItem *, so a message only a button answers fails to compile. The body sends no message. The root registers with
 * the runtime's C API only, in the one shape Drydock's verifier follows (README.md "Objective-C methods"): literal
 * names, every member looked up before any is added. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

id __recaulk_objc_status_item_button(NSStatusItem *self, SEL _cmd) {
    (void)_cmd;
    return self;
}

__attribute__((noinline)) void __recaulk_objc_activate_status_item(void) {
    Class cls = objc_getClass(RECAULK_STATUS_ITEM_BUTTON_CLASS);
    if (!cls) return;
    SEL button = sel_registerName(RECAULK_STATUS_ITEM_BUTTON_SELECTOR);
    if (class_getInstanceMethod(cls, button)) return;
    if (class_addMethod(cls, button, (IMP)__recaulk_objc_status_item_button, RECAULK_STATUS_ITEM_BUTTON_ENCODING))
        __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_status_item();
    __recaulk_objc_pin_if_added();
}
