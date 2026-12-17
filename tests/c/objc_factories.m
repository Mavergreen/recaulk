#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>

/* Measured by running factories.m with Cocoa on Intel macOS 15.8.3, run 50173950717.
 * Compare behavior and intrinsic sizing, not the fonts' pixel widths across systems. */
@interface NSTextField (FactoryTest)
+ (instancetype)labelWithString:(NSString *)s;
+ (instancetype)wrappingLabelWithString:(NSString *)s;
+ (instancetype)labelWithAttributedString:(NSAttributedString *)s;
+ (instancetype)textFieldWithString:(NSString *)s;
@end
@interface NSButton (FactoryTest)
+ (instancetype)buttonWithTitle:(NSString *)s target:(id)t action:(SEL)a;
+ (instancetype)buttonWithImage:(NSImage *)im target:(id)t action:(SEL)a;
+ (instancetype)buttonWithTitle:(NSString *)s image:(NSImage *)im target:(id)t action:(SEL)a;
+ (instancetype)checkboxWithTitle:(NSString *)s target:(id)t action:(SEL)a;
+ (instancetype)radioButtonWithTitle:(NSString *)s target:(id)t action:(SEL)a;
@end
@interface NSImageView (FactoryTest)
+ (instancetype)imageViewWithImage:(NSImage *)im;
@end

static int allocations, live;
#define TRACK(name, base) \
@interface name : base @end \
@implementation name \
+ (id)allocWithZone:(NSZone *)zone { allocations++; return [super allocWithZone:zone]; } \
- (id)initWithFrame:(NSRect)frame { if ((self = [super initWithFrame:frame])) live++; return self; } \
- (void)dealloc { live--; [super dealloc]; } \
@end
TRACK(TestField, NSTextField)
TRACK(TestButton, NSButton)
TRACK(TestImage, NSImageView)

@interface Target : NSObject { @public int clicks; } @end
@implementation Target
- (void)clicked:(id)sender { clicks++; }
@end

#ifdef EXISTING
@implementation NSTextField (Existing)
+ (instancetype)labelWithString:(NSString *)s { return nil; }
@end
@implementation NSButton (Existing)
+ (instancetype)buttonWithImage:(NSImage *)im target:(id)t action:(SEL)a { return nil; }
@end
@implementation NSImageView (Existing)
+ (instancetype)imageViewWithImage:(NSImage *)im { return nil; }
@end
#endif

static void fields(Class cls) {
    NSAttributedString *a = [[[NSAttributedString alloc] initWithString:@"Hi"
        attributes:@{@"marker":@1, NSFontAttributeName:[NSFont systemFontOfSize:18]}] autorelease];
    NSTextField *items[] = {[cls labelWithString:@"Hi"], [cls wrappingLabelWithString:@"Hi"],
                            [cls labelWithAttributedString:a], [cls textFieldWithString:@"Hi"]};
    for (int i = 0; i < 4; ++i) {
        NSTextField *f = items[i];
        NSTextFieldCell *cell = [f cell];
        assert([f class] == cls && [[f stringValue] isEqual:@"Hi"]);
        assert([f isEditable] == (i == 3) && [f isSelectable] == (i == 1 || i == 3));
        assert([f isBezeled] == (i == 3) && [f drawsBackground] == (i == 3) && ![f isBordered]);
        assert([f alignment] == NSNaturalTextAlignment);
        assert(![cell usesSingleLineMode] && [cell isScrollable] == (i == 3));
        assert([cell lineBreakMode] == ((i == 1 || i == 2) ? NSLineBreakByWordWrapping : NSLineBreakByClipping));
        assert([cell wraps] == (i == 1 || i == 2));
        assert([f frame].size.width > 0 && [f intrinsicContentSize].height > 0);
    }
    assert([[[items[2] attributedStringValue] attribute:@"marker" atIndex:0 effectiveRange:NULL] isEqual:@1]);
}

static void buttons(Class cls, NSImage *im) {
    Target *t = [[[Target alloc] init] autorelease];
    SEL a = @selector(clicked:);
    NSButton *items[] = {[cls buttonWithTitle:@"Hi" target:t action:a],
        [cls buttonWithImage:im target:t action:a], [cls buttonWithTitle:@"Hi" image:im target:t action:a],
        [cls checkboxWithTitle:@"Hi" target:t action:a], [cls radioButtonWithTitle:@"Hi" target:t action:a]};
    for (int i = 0; i < 5; ++i) {
        NSButton *b = items[i];
        NSButtonCell *cell = [b cell];
        assert([b class] == cls && [b target] == t && [b action] == a);
        assert(i == 1 || [[b title] isEqual:@"Hi"]);
        if (i == 1 || i == 2) assert([b image] == im);
        assert([b imagePosition] == (i == 0 ? NSNoImage : i == 1 ? NSImageOnly : NSImageLeft));
        assert([cell imageScaling] == NSImageScaleProportionallyDown);
        assert([b isBordered] == (i < 3) && [b intrinsicContentSize].height > 0 && [b frame].size.width > 0);
        assert([cell showsStateBy] == (i < 3 ? 0 : NSContentsCellMask));
        [b performClick:nil];
        assert(t->clicks == 1 && [b state] == NSOnState);
        [b performClick:nil];
        assert(t->clicks == 2 && [b state] == (i == 4 ? NSOnState : NSOffState));
        t->clicks = 0;
    }
}

static void picture(Class cls, NSImage *im) {
    NSImageView *v = [cls imageViewWithImage:im];
    assert([v class] == cls && [v image] == im && ![v isEditable]);
    assert([v imageScaling] == NSImageScaleProportionallyDown && [v imageAlignment] == NSImageAlignCenter);
    assert(NSEqualSizes([v frame].size, NSZeroSize) && NSEqualSizes([v intrinsicContentSize], [im size]));
}

extern void __recaulk_objc_activate_text_field_factories(void);
extern void __recaulk_objc_activate_button_factories(void);
extern void __recaulk_objc_activate_image_view_factories(void);

int main(void) {
    struct { Class cls; SEL selector; } methods[] = {
        {[NSTextField class], @selector(labelWithString:)},
        {[NSButton class], @selector(buttonWithImage:target:action:)},
        {[NSImageView class], @selector(imageViewWithImage:)},
#ifndef EXISTING
        {[NSTextField class], @selector(wrappingLabelWithString:)},
        {[NSTextField class], @selector(labelWithAttributedString:)},
        {[NSTextField class], @selector(textFieldWithString:)},
        {[NSButton class], @selector(buttonWithTitle:target:action:)},
        {[NSButton class], @selector(buttonWithTitle:image:target:action:)},
        {[NSButton class], @selector(checkboxWithTitle:target:action:)},
        {[NSButton class], @selector(radioButtonWithTitle:target:action:)},
#endif
    };
    enum { count = sizeof methods / sizeof methods[0] };
    IMP initial[count];
    for (int i = 0; i < count; i++) {
        Method m = class_getClassMethod(methods[i].cls, methods[i].selector);
        assert(m);
        initial[i] = method_getImplementation(m);
    }
    /* Repeat the activation already performed by the load-time constructors. */
    __recaulk_objc_activate_text_field_factories();
    __recaulk_objc_activate_button_factories();
    __recaulk_objc_activate_image_view_factories();
    for (int i = 0; i < count; i++) {
        Method m = class_getClassMethod(methods[i].cls, methods[i].selector);
        assert(m && initial[i] == method_getImplementation(m));
    }
    @autoreleasepool {
#ifdef EXISTING
        assert(![NSTextField labelWithString:@"x"]);
        assert(![NSButton buttonWithImage:nil target:nil action:NULL]);
        assert(![NSImageView imageViewWithImage:nil]);
        assert(![NSTextField respondsToSelector:@selector(textFieldWithString:)]);
        assert(![NSButton respondsToSelector:@selector(checkboxWithTitle:target:action:)]);
        return 0;
#endif
        CFDictionaryRef session = CGSessionCopyCurrentDictionary();
        if (!session) { puts("SKIP: no window server session"); return 77; }
        CFRelease(session);
        [NSApplication sharedApplication];
        @autoreleasepool {
            NSImage *im = [[[NSImage alloc] initWithSize:NSMakeSize(29, 17)] autorelease];
            fields([NSTextField class]); fields([TestField class]);
            buttons([NSButton class], im); buttons([TestButton class], im);
            picture([NSImageView class], im); picture([TestImage class], im);
            assert(allocations == 10 && live == 10);
        }
        assert(live == 0);
    }
    return 0;
}
