/* spec: README.md "Objective-C methods" and tests/c/objc_factories.m */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

static NSButton *button(Class cls, NSString *title, NSImage *image, NSButtonType type, id target, SEL action) {
    NSButton *allocated = [cls alloc];
    NSButton *b = [[allocated initWithFrame:NSZeroRect] autorelease];
    if (title) [b setTitle:title];
    [b setBezelStyle:type == NSMomentaryPushInButton ? NSRoundedBezelStyle : NSRegularSquareBezelStyle];
    [b setButtonType:type];
    if (image) {
        [b setImage:image];
        [b setImagePosition:title ? NSImageLeft : NSImageOnly];
    }
    NSButtonCell *cell = [b cell];
    [cell setImageScaling:NSImageScaleProportionallyDown];
    [b setTarget:target];
    [b setAction:action];
    [b sizeToFit];
    return b;
}

NSButton *__recaulk_objc_button_title(Class cls, SEL cmd, NSString *title, id target, SEL action) {
    return button(cls, title ?: @"", nil, NSMomentaryPushInButton, target, action);
}
NSButton *__recaulk_objc_button_image(Class cls, SEL cmd, NSImage *image, id target, SEL action) {
    return button(cls, nil, image, NSMomentaryPushInButton, target, action);
}
NSButton *__recaulk_objc_button_title_image(Class cls, SEL cmd, NSString *title, NSImage *image, id target, SEL action) {
    return button(cls, title ?: @"", image, NSMomentaryPushInButton, target, action);
}
NSButton *__recaulk_objc_button_checkbox(Class cls, SEL cmd, NSString *title, id target, SEL action) {
    return button(cls, title ?: @"", nil, NSSwitchButton, target, action);
}
NSButton *__recaulk_objc_button_radio(Class cls, SEL cmd, NSString *title, id target, SEL action) {
    return button(cls, title ?: @"", nil, NSRadioButton, target, action);
}

__attribute__((noinline)) void __recaulk_objc_activate_button_factories(void) {
    Class cls = objc_getClass(RECAULK_BUTTON_TITLE_CLASS);
    if (!cls) return;
    SEL title = sel_registerName(RECAULK_BUTTON_TITLE_SELECTOR);
    SEL image = sel_registerName(RECAULK_BUTTON_IMAGE_SELECTOR);
    SEL title_image = sel_registerName(RECAULK_BUTTON_TITLE_IMAGE_SELECTOR);
    SEL checkbox = sel_registerName(RECAULK_BUTTON_CHECKBOX_SELECTOR);
    SEL radio = sel_registerName(RECAULK_BUTTON_RADIO_SELECTOR);
    if (class_getClassMethod(cls, title) ||
        class_getClassMethod(cls, image) ||
        class_getClassMethod(cls, title_image) ||
        class_getClassMethod(cls, checkbox) ||
        class_getClassMethod(cls, radio)) return;
    Class meta = object_getClass(cls);
    if (class_addMethod(meta, title, (IMP)__recaulk_objc_button_title, RECAULK_BUTTON_TITLE_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, image, (IMP)__recaulk_objc_button_image, RECAULK_BUTTON_IMAGE_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, title_image, (IMP)__recaulk_objc_button_title_image, RECAULK_BUTTON_TITLE_IMAGE_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, checkbox, (IMP)__recaulk_objc_button_checkbox, RECAULK_BUTTON_CHECKBOX_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, radio, (IMP)__recaulk_objc_button_radio, RECAULK_BUTTON_RADIO_ENCODING))
        __recaulk_objc_added = 1;
    __asm__ volatile("" ::: "memory");
}

__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_button_factories();
    __recaulk_objc_pin_if_added();
}
