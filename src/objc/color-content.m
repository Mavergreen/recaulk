/* The content and accent colors 10.14 added to NSColor (MacOSX11.3.sdk NSColor.h, each API_AVAILABLE(macos(10.14))),
 * as one schema-2 group behind its own root, ___recaulk_objc_activate_color_content: each is the 10.9 color that draws
 * the same element, so a window of them looks as 10.9's own controls do. The root registers with the runtime's C API only, in the one shape Drydock's verifier follows (README.md
 * "Objective-C methods"): literal names, every member looked up before any is added. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

/* 10.9 leaves the text of an inactive selection in its own color */
NSColor *__recaulk_objc_color_unemphasized_selected_text_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor textColor];
}
/* 10.9's inactive selection background */
NSColor *__recaulk_objc_color_unemphasized_selected_text_background_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor secondarySelectedControlColor];
}
/* 10.9's inactive selection background */
NSColor *__recaulk_objc_color_unemphasized_selected_content_background_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor secondarySelectedControlColor];
}
/* 10.9's active selection background in tables and outlines */
NSColor *__recaulk_objc_color_selected_content_background_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor alternateSelectedControlColor];
}
/* 10.9's line between table cells */
NSColor *__recaulk_objc_color_separator_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor gridColor];
}
/* 10.9's alternating table row colors */
NSArray *__recaulk_objc_color_alternating_content_background_colors(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor controlAlternatingRowBackgroundColors];
}
/* 10.9's accent: the user's control tint (Blue or Graphite, General preferences) */
NSColor *__recaulk_objc_color_control_accent_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor colorForControlTint:[NSColor currentControlTint]];
}

__attribute__((noinline)) void __recaulk_objc_activate_color_content(void) {
    Class cls = objc_getClass(RECAULK_COLOR_UNEMPHASIZED_SELECTED_TEXT_CLASS);
    if (!cls) return;
    SEL s0 = sel_registerName(RECAULK_COLOR_UNEMPHASIZED_SELECTED_TEXT_SELECTOR);
    SEL s1 = sel_registerName(RECAULK_COLOR_UNEMPHASIZED_SELECTED_TEXT_BACKGROUND_SELECTOR);
    SEL s2 = sel_registerName(RECAULK_COLOR_UNEMPHASIZED_SELECTED_CONTENT_BACKGROUND_SELECTOR);
    SEL s3 = sel_registerName(RECAULK_COLOR_SELECTED_CONTENT_BACKGROUND_SELECTOR);
    SEL s4 = sel_registerName(RECAULK_COLOR_SEPARATOR_SELECTOR);
    SEL s5 = sel_registerName(RECAULK_COLOR_ALTERNATING_CONTENT_BACKGROUNDS_SELECTOR);
    SEL s6 = sel_registerName(RECAULK_COLOR_CONTROL_ACCENT_SELECTOR);
    if (class_getClassMethod(cls, s0) || class_getClassMethod(cls, s1) || class_getClassMethod(cls, s2) ||
        class_getClassMethod(cls, s3) || class_getClassMethod(cls, s4) || class_getClassMethod(cls, s5) ||
        class_getClassMethod(cls, s6)) return;
    Class meta = object_getClass(cls);
    if (class_addMethod(meta, s0, (IMP)__recaulk_objc_color_unemphasized_selected_text_color, RECAULK_COLOR_UNEMPHASIZED_SELECTED_TEXT_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s1, (IMP)__recaulk_objc_color_unemphasized_selected_text_background_color, RECAULK_COLOR_UNEMPHASIZED_SELECTED_TEXT_BACKGROUND_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s2, (IMP)__recaulk_objc_color_unemphasized_selected_content_background_color, RECAULK_COLOR_UNEMPHASIZED_SELECTED_CONTENT_BACKGROUND_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s3, (IMP)__recaulk_objc_color_selected_content_background_color, RECAULK_COLOR_SELECTED_CONTENT_BACKGROUND_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s4, (IMP)__recaulk_objc_color_separator_color, RECAULK_COLOR_SEPARATOR_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s5, (IMP)__recaulk_objc_color_alternating_content_background_colors, RECAULK_COLOR_ALTERNATING_CONTENT_BACKGROUNDS_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s6, (IMP)__recaulk_objc_color_control_accent_color, RECAULK_COLOR_CONTROL_ACCENT_ENCODING))
        __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_color_content();
    __recaulk_objc_pin_if_added();
}
