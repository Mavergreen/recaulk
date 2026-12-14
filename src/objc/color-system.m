/* +[NSColor secondaryLabelColor], +tertiaryLabelColor, +quaternaryLabelColor, +placeholderTextColor and the system
 * colors 10.10 added (MacOSX11.3.sdk NSColor.h, each API_AVAILABLE(macos(10.10))), as one schema-2 group behind its own
 * root, ___recaulk_objc_activate_color_system. The label colors are labelColor (color.m: controlTextColor, what 10.9
 * draws a label in) at falling opacity, the order NSColor.h gives them; each system color is its documented sRGB value. The root registers with the runtime's C API only, in the one shape Drydock's verifier follows (README.md
 * "Objective-C methods"): literal names, every member looked up before any is added. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "providers-generated.h"
#include "pin-self.h"

/* spec: MacOSX11.3.sdk NSColor.h: "Foreground color for secondary static text and related elements"; labelColor (color.m) at 50% opacity */
NSColor *__recaulk_objc_color_secondary_label_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [[NSColor controlTextColor] colorWithAlphaComponent:0.5];
}
/* spec: MacOSX11.3.sdk NSColor.h: "Foreground color for disabled static text and related elements"; labelColor (color.m) at 25% opacity */
NSColor *__recaulk_objc_color_tertiary_label_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [[NSColor controlTextColor] colorWithAlphaComponent:0.25];
}
/* spec: MacOSX11.3.sdk NSColor.h: "Foreground color for large secondary or disabled static text, separators, large glyphs/icons, etc"; labelColor (color.m) at 10% opacity */
NSColor *__recaulk_objc_color_quaternary_label_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [[NSColor controlTextColor] colorWithAlphaComponent:0.1];
}
/* spec: MacOSX11.3.sdk NSColor.h: "Foreground color for placeholder text in controls or text views"; labelColor (color.m) at 25% opacity */
NSColor *__recaulk_objc_color_placeholder_text_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [[NSColor controlTextColor] colorWithAlphaComponent:0.25];
}
/* spec: Apple Human Interface Guidelines, macOS "Color": the system color's default (light) sRGB value, 0 122 255 */
NSColor *__recaulk_objc_color_system_blue_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor colorWithSRGBRed:0 / 255.0 green:122 / 255.0 blue:255 / 255.0 alpha:1.0];
}
/* spec: Apple Human Interface Guidelines, macOS "Color": the system color's default (light) sRGB value, 162 132 94 */
NSColor *__recaulk_objc_color_system_brown_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor colorWithSRGBRed:162 / 255.0 green:132 / 255.0 blue:94 / 255.0 alpha:1.0];
}
/* spec: Apple Human Interface Guidelines, macOS "Color": the system color's default (light) sRGB value, 142 142 147 */
NSColor *__recaulk_objc_color_system_gray_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor colorWithSRGBRed:142 / 255.0 green:142 / 255.0 blue:147 / 255.0 alpha:1.0];
}
/* spec: Apple Human Interface Guidelines, macOS "Color": the system color's default (light) sRGB value, 40 205 65 */
NSColor *__recaulk_objc_color_system_green_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor colorWithSRGBRed:40 / 255.0 green:205 / 255.0 blue:65 / 255.0 alpha:1.0];
}
/* spec: Apple Human Interface Guidelines, macOS "Color": the system color's default (light) sRGB value, 255 149 0 */
NSColor *__recaulk_objc_color_system_orange_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor colorWithSRGBRed:255 / 255.0 green:149 / 255.0 blue:0 / 255.0 alpha:1.0];
}
/* spec: Apple Human Interface Guidelines, macOS "Color": the system color's default (light) sRGB value, 255 45 85 */
NSColor *__recaulk_objc_color_system_pink_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor colorWithSRGBRed:255 / 255.0 green:45 / 255.0 blue:85 / 255.0 alpha:1.0];
}
/* spec: Apple Human Interface Guidelines, macOS "Color": the system color's default (light) sRGB value, 175 82 222 */
NSColor *__recaulk_objc_color_system_purple_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor colorWithSRGBRed:175 / 255.0 green:82 / 255.0 blue:222 / 255.0 alpha:1.0];
}
/* spec: Apple Human Interface Guidelines, macOS "Color": the system color's default (light) sRGB value, 255 59 48 */
NSColor *__recaulk_objc_color_system_red_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor colorWithSRGBRed:255 / 255.0 green:59 / 255.0 blue:48 / 255.0 alpha:1.0];
}
/* spec: Apple Human Interface Guidelines, macOS "Color": the system color's default (light) sRGB value, 255 204 0 */
NSColor *__recaulk_objc_color_system_yellow_color(Class self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return [NSColor colorWithSRGBRed:255 / 255.0 green:204 / 255.0 blue:0 / 255.0 alpha:1.0];
}

__attribute__((noinline)) void __recaulk_objc_activate_color_system(void) {
    Class cls = objc_getClass(RECAULK_COLOR_SECONDARY_LABEL_CLASS);
    if (!cls) return;
    SEL s0 = sel_registerName(RECAULK_COLOR_SECONDARY_LABEL_SELECTOR);
    SEL s1 = sel_registerName(RECAULK_COLOR_TERTIARY_LABEL_SELECTOR);
    SEL s2 = sel_registerName(RECAULK_COLOR_QUATERNARY_LABEL_SELECTOR);
    SEL s3 = sel_registerName(RECAULK_COLOR_PLACEHOLDER_TEXT_SELECTOR);
    SEL s4 = sel_registerName(RECAULK_COLOR_SYSTEM_BLUE_SELECTOR);
    SEL s5 = sel_registerName(RECAULK_COLOR_SYSTEM_BROWN_SELECTOR);
    SEL s6 = sel_registerName(RECAULK_COLOR_SYSTEM_GRAY_SELECTOR);
    SEL s7 = sel_registerName(RECAULK_COLOR_SYSTEM_GREEN_SELECTOR);
    SEL s8 = sel_registerName(RECAULK_COLOR_SYSTEM_ORANGE_SELECTOR);
    SEL s9 = sel_registerName(RECAULK_COLOR_SYSTEM_PINK_SELECTOR);
    SEL s10 = sel_registerName(RECAULK_COLOR_SYSTEM_PURPLE_SELECTOR);
    SEL s11 = sel_registerName(RECAULK_COLOR_SYSTEM_RED_SELECTOR);
    SEL s12 = sel_registerName(RECAULK_COLOR_SYSTEM_YELLOW_SELECTOR);
    if (class_getClassMethod(cls, s0) || class_getClassMethod(cls, s1) || class_getClassMethod(cls, s2) ||
        class_getClassMethod(cls, s3) || class_getClassMethod(cls, s4) || class_getClassMethod(cls, s5) ||
        class_getClassMethod(cls, s6) || class_getClassMethod(cls, s7) || class_getClassMethod(cls, s8) ||
        class_getClassMethod(cls, s9) || class_getClassMethod(cls, s10) || class_getClassMethod(cls, s11) ||
        class_getClassMethod(cls, s12)) return;
    Class meta = object_getClass(cls);
    if (class_addMethod(meta, s0, (IMP)__recaulk_objc_color_secondary_label_color, RECAULK_COLOR_SECONDARY_LABEL_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s1, (IMP)__recaulk_objc_color_tertiary_label_color, RECAULK_COLOR_TERTIARY_LABEL_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s2, (IMP)__recaulk_objc_color_quaternary_label_color, RECAULK_COLOR_QUATERNARY_LABEL_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s3, (IMP)__recaulk_objc_color_placeholder_text_color, RECAULK_COLOR_PLACEHOLDER_TEXT_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s4, (IMP)__recaulk_objc_color_system_blue_color, RECAULK_COLOR_SYSTEM_BLUE_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s5, (IMP)__recaulk_objc_color_system_brown_color, RECAULK_COLOR_SYSTEM_BROWN_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s6, (IMP)__recaulk_objc_color_system_gray_color, RECAULK_COLOR_SYSTEM_GRAY_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s7, (IMP)__recaulk_objc_color_system_green_color, RECAULK_COLOR_SYSTEM_GREEN_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s8, (IMP)__recaulk_objc_color_system_orange_color, RECAULK_COLOR_SYSTEM_ORANGE_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s9, (IMP)__recaulk_objc_color_system_pink_color, RECAULK_COLOR_SYSTEM_PINK_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s10, (IMP)__recaulk_objc_color_system_purple_color, RECAULK_COLOR_SYSTEM_PURPLE_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s11, (IMP)__recaulk_objc_color_system_red_color, RECAULK_COLOR_SYSTEM_RED_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(meta, s12, (IMP)__recaulk_objc_color_system_yellow_color, RECAULK_COLOR_SYSTEM_YELLOW_ENCODING))
        __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_color_system();
    __recaulk_objc_pin_if_added();
}
