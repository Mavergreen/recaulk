/* NSViewController's viewDidLoad, viewWillAppear, viewDidAppear, viewWillDisappear, viewDidDisappear, viewWillLayout
 * and viewDidLayout (10.10), as one schema-2 group behind its own root, ___recaulk_objc_activate_viewcontroller. Each is a
 * no-op, as NSViewController's own are on 10.10, so a subclass's [super viewDidLoad] returns. 10.9's AppKit never
 * sends them. The root registers with the runtime's C API only, in the one shape Drydock's verifier follows
 * (README.md "Objective-C methods"): literal names, every member looked up before any is added. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"
void __recaulk_objc_viewcontroller_did_load(NSViewController *self, SEL _cmd) {
    (void)self;
    (void)_cmd;
}
void __recaulk_objc_viewcontroller_will_appear(NSViewController *self, SEL _cmd) {
    (void)self;
    (void)_cmd;
}
void __recaulk_objc_viewcontroller_did_appear(NSViewController *self, SEL _cmd) {
    (void)self;
    (void)_cmd;
}
void __recaulk_objc_viewcontroller_will_disappear(NSViewController *self, SEL _cmd) {
    (void)self;
    (void)_cmd;
}
void __recaulk_objc_viewcontroller_did_disappear(NSViewController *self, SEL _cmd) {
    (void)self;
    (void)_cmd;
}
void __recaulk_objc_viewcontroller_will_layout(NSViewController *self, SEL _cmd) {
    (void)self;
    (void)_cmd;
}
void __recaulk_objc_viewcontroller_did_layout(NSViewController *self, SEL _cmd) {
    (void)self;
    (void)_cmd;
}

__attribute__((noinline)) void __recaulk_objc_activate_viewcontroller(void) {
    Class cls = objc_getClass(RECAULK_VC_DID_LOAD_CLASS);
    if (!cls) return;
    SEL did_load = sel_registerName(RECAULK_VC_DID_LOAD_SELECTOR);
    SEL will_appear = sel_registerName(RECAULK_VC_WILL_APPEAR_SELECTOR);
    SEL did_appear = sel_registerName(RECAULK_VC_DID_APPEAR_SELECTOR);
    SEL will_disappear = sel_registerName(RECAULK_VC_WILL_DISAPPEAR_SELECTOR);
    SEL did_disappear = sel_registerName(RECAULK_VC_DID_DISAPPEAR_SELECTOR);
    SEL will_layout = sel_registerName(RECAULK_VC_WILL_LAYOUT_SELECTOR);
    SEL did_layout = sel_registerName(RECAULK_VC_DID_LAYOUT_SELECTOR);
    if (class_getInstanceMethod(cls, did_load) ||
        class_getInstanceMethod(cls, will_appear) ||
        class_getInstanceMethod(cls, did_appear) ||
        class_getInstanceMethod(cls, will_disappear) ||
        class_getInstanceMethod(cls, did_disappear) ||
        class_getInstanceMethod(cls, will_layout) ||
        class_getInstanceMethod(cls, did_layout))
        return;
    if (class_addMethod(cls, did_load, (IMP)__recaulk_objc_viewcontroller_did_load, RECAULK_VC_DID_LOAD_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(cls, will_appear, (IMP)__recaulk_objc_viewcontroller_will_appear, RECAULK_VC_WILL_APPEAR_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(cls, did_appear, (IMP)__recaulk_objc_viewcontroller_did_appear, RECAULK_VC_DID_APPEAR_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(cls, will_disappear, (IMP)__recaulk_objc_viewcontroller_will_disappear, RECAULK_VC_WILL_DISAPPEAR_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(cls, did_disappear, (IMP)__recaulk_objc_viewcontroller_did_disappear, RECAULK_VC_DID_DISAPPEAR_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(cls, will_layout, (IMP)__recaulk_objc_viewcontroller_will_layout, RECAULK_VC_WILL_LAYOUT_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(cls, did_layout, (IMP)__recaulk_objc_viewcontroller_did_layout, RECAULK_VC_DID_LAYOUT_ENCODING))
        __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_viewcontroller();
    __recaulk_objc_pin_if_added();
}
