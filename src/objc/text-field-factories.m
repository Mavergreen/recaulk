/* spec: README.md "Objective-C methods" and tests/c/objc_factories.m */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

static NSTextField *field(Class cls, BOOL wraps, BOOL editable, BOOL selectable) {
    NSTextField *allocated = [cls alloc];
    NSTextField *f = [[allocated initWithFrame:NSZeroRect] autorelease];
    [f setFont:[NSFont systemFontOfSize:[NSFont systemFontSize]]];
    [f setEditable:editable];
    [f setSelectable:selectable];
    [f setBezeled:editable];
    [f setDrawsBackground:editable];
    [f setTextColor:[NSColor controlTextColor]];
    [f setAlignment:NSNaturalTextAlignment];
    NSTextFieldCell *cell = [f cell];
    [cell setUsesSingleLineMode:NO];
    [cell setLineBreakMode:wraps ? NSLineBreakByWordWrapping : NSLineBreakByClipping];
    [cell setScrollable:editable];
    return f;
}

static NSTextField *plainField(Class cls, NSString *text, BOOL wraps, BOOL editable) {
    NSTextField *f = field(cls, wraps, editable, wraps || editable);
    [f setStringValue:text ?: @""];
    [f sizeToFit];
    return f;
}

NSTextField *__recaulk_objc_text_field_label(Class cls, SEL cmd, NSString *text) {
    return plainField(cls, text, NO, NO);
}
NSTextField *__recaulk_objc_text_field_wrapping_label(Class cls, SEL cmd, NSString *text) {
    return plainField(cls, text, YES, NO);
}
NSTextField *__recaulk_objc_text_field_attributed_label(Class cls, SEL cmd, NSAttributedString *text) {
    NSTextField *f = field(cls, YES, NO, NO);
    if (text) [f setAttributedStringValue:text];
    [f sizeToFit];
    return f;
}
NSTextField *__recaulk_objc_text_field_editable(Class cls, SEL cmd, NSString *text) {
    return plainField(cls, text, NO, YES);
}

__attribute__((noinline)) void __recaulk_objc_activate_text_field_factories(void) {
    Class cls = objc_getClass(RECAULK_TEXT_FIELD_LABEL_CLASS);
    if (!cls) return;
    SEL label = sel_registerName(RECAULK_TEXT_FIELD_LABEL_SELECTOR);
    SEL wrapping_label = sel_registerName(RECAULK_TEXT_FIELD_WRAPPING_LABEL_SELECTOR);
    SEL attributed_label = sel_registerName(RECAULK_TEXT_FIELD_ATTRIBUTED_LABEL_SELECTOR);
    SEL editable = sel_registerName(RECAULK_TEXT_FIELD_EDITABLE_SELECTOR);
    if (class_getClassMethod(cls, label) ||
        class_getClassMethod(cls, wrapping_label) ||
        class_getClassMethod(cls, attributed_label) ||
        class_getClassMethod(cls, editable)) return;
    Class meta = object_getClass(cls);
    if (class_addMethod(meta, label, (IMP)__recaulk_objc_text_field_label, RECAULK_TEXT_FIELD_LABEL_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, wrapping_label, (IMP)__recaulk_objc_text_field_wrapping_label, RECAULK_TEXT_FIELD_WRAPPING_LABEL_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, attributed_label, (IMP)__recaulk_objc_text_field_attributed_label, RECAULK_TEXT_FIELD_ATTRIBUTED_LABEL_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, editable, (IMP)__recaulk_objc_text_field_editable, RECAULK_TEXT_FIELD_EDITABLE_ENCODING))
        __recaulk_objc_added = 1;
    __asm__ volatile("" ::: "memory");
}

__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_text_field_factories();
    __recaulk_objc_pin_if_added();
}
