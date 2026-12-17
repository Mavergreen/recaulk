/* spec: README.md "Objective-C methods" -- select the instance accessor
 * independently of the graphicsContextWithCGContext:flipped: constructor. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

CGContextRef __recaulk_objc_graphics_port(NSGraphicsContext *self, SEL _cmd) {
    (void)_cmd;
    return (CGContextRef)[self graphicsPort];
}

__attribute__((noinline)) void __recaulk_objc_activate_graphics_port(void) {
    Class cls = objc_getClass(RECAULK_GRAPHICS_PORT_CLASS);
    if (!cls) return;
    SEL port = sel_registerName(RECAULK_GRAPHICS_PORT_SELECTOR);
    if (class_getInstanceMethod(cls, port)) return;
    if (class_addMethod(cls, port, (IMP)__recaulk_objc_graphics_port, RECAULK_GRAPHICS_PORT_ENCODING))
        __recaulk_objc_added = 1;
}

__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_graphics_port();
    __recaulk_objc_pin_if_added();
}
