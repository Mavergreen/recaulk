/* -[CAOpenGLLayer colorspace] and -setColorspace: (MacOSX11.3.sdk CAOpenGLLayer.h; 10.9's CAOpenGLLayer has neither),
 * as one schema-2 group behind its own root, ___recaulk_objc_activate_opengl_layer. The layer keeps the space it is
 * given, retained, in an associated object, so the getter returns what was set (NULL until then, the property's
 * default). 10.9's CAOpenGLLayer matches no rendered frame to any space, as 11.3's does with a NULL one ("If nil, no
 * colormatching occurs"), so a space that is set changes what the getter reads and nothing on screen. Neither body
 * sends a message. The root registers with the runtime's C API only, in the one shape Drydock's verifier follows (README.md
 * "Objective-C methods"): literal names, every member looked up before any is added. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

static char colorspace_key;

CGColorSpaceRef __recaulk_objc_opengl_layer_colorspace(id self, SEL _cmd) {
    (void)_cmd;
    return (CGColorSpaceRef)objc_getAssociatedObject(self, &colorspace_key);
}
void __recaulk_objc_opengl_layer_set_colorspace(id self, SEL _cmd, CGColorSpaceRef space) {
    (void)_cmd;
    objc_setAssociatedObject(self, &colorspace_key, (id)space, OBJC_ASSOCIATION_RETAIN);
}

__attribute__((noinline)) void __recaulk_objc_activate_opengl_layer(void) {
    Class cls = objc_getClass(RECAULK_OPENGL_LAYER_COLORSPACE_CLASS);
    if (!cls) return;
    SEL s0 = sel_registerName(RECAULK_OPENGL_LAYER_COLORSPACE_SELECTOR);
    SEL s1 = sel_registerName(RECAULK_OPENGL_LAYER_SET_COLORSPACE_SELECTOR);
    if (class_getInstanceMethod(cls, s0) || class_getInstanceMethod(cls, s1)) return;
    if (class_addMethod(cls, s0, (IMP)__recaulk_objc_opengl_layer_colorspace, RECAULK_OPENGL_LAYER_COLORSPACE_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(cls, s1, (IMP)__recaulk_objc_opengl_layer_set_colorspace, RECAULK_OPENGL_LAYER_SET_COLORSPACE_ENCODING))
        __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_opengl_layer();
    __recaulk_objc_pin_if_added();
}
