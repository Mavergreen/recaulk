/* spec: README.md "Objective-C methods" and tests/c/objc_factories.m */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

NSImageView *__recaulk_objc_image_view_image(Class cls, SEL cmd, NSImage *image) {
    NSImageView *allocated = [cls alloc];
    NSImageView *view = [[allocated initWithFrame:NSZeroRect] autorelease];
    [view setImage:image];
    [view setImageScaling:NSImageScaleProportionallyDown];
    return view;
}

__attribute__((noinline)) void __recaulk_objc_activate_image_view_factories(void) {
    Class cls = objc_getClass(RECAULK_IMAGE_VIEW_IMAGE_CLASS);
    if (!cls) return;
    SEL image = sel_registerName(RECAULK_IMAGE_VIEW_IMAGE_SELECTOR);
    if (class_getClassMethod(cls, image)) return;
    Class meta = object_getClass(cls);
    if (class_addMethod(meta, image, (IMP)__recaulk_objc_image_view_image, RECAULK_IMAGE_VIEW_IMAGE_ENCODING))
        __recaulk_objc_added = 1;
    __asm__ volatile("" ::: "memory");
}

__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_image_view_factories();
    __recaulk_objc_pin_if_added();
}
