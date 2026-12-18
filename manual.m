#import <Cocoa/Cocoa.h>
#include <dlfcn.h>
#include <stdio.h>
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 101100
@interface NSObject (LayoutProbe)
- (id)widthAnchor;
- (id)safeAreaLayoutGuide;
+ (void)activateConstraints:(NSArray *)constraints;
+ (void)deactivateConstraints:(NSArray *)constraints;
- (id)heightAnchor;
- (id)firstBaselineAnchor;
- (id)lastBaselineAnchor;
- (id)constraintEqualToAnchor:(id)other;
- (id)constraintEqualToConstant:(CGFloat)c;
- (void)setActive:(BOOL)flag;
- (BOOL)isActive;
- (void)addLayoutGuide:(id)guide;
- (void)removeLayoutGuide:(id)guide;
- (id)owningView;
- (NSArray *)layoutGuides;
@end
#endif
static int has(NSView *v, NSLayoutConstraint *c) {
    return [v.constraints indexOfObjectIdenticalTo:c] != NSNotFound;
}
static void activate(NSLayoutConstraint *c, const char *label) {
    @try { [c setActive:YES]; printf("EDGE %s active=%d\n", label, [c isActive]); }
    @catch (NSException *ex) { printf("EDGE %s exception=%s\n", label, ex.name.UTF8String); }
}
int main(int argc, char **argv) { @autoreleasepool {
    setbuf(stdout,NULL);
    if (argc>1 && !dlopen(argv[1],RTLD_LOCAL|RTLD_NOW)) { puts(dlerror()); return 2; }
    [NSApplication sharedApplication];
    NSView *root=[NSView new], *a=[NSView new];
    [root addSubview:a];
    id g=[NSClassFromString(@"NSLayoutGuide") new];
    [root addLayoutGuide:g];
    NSLayoutConstraint *c=[[g widthAnchor] constraintEqualToAnchor:[a widthAnchor]];
    @try {
        [root addConstraint:c];
        printf("EDGE manual active=%d host=%d\n", [c isActive],has(root,c));
        [root removeConstraint:c];
    } @catch (NSException *ex) { printf("EDGE manual exception=%s\n",ex.name.UTF8String); }
    [NSLayoutConstraint activateConstraints:@[c]];
    printf("EDGE array active=%d host=%d\n",[c isActive],has(root,c));
    [NSLayoutConstraint deactivateConstraints:@[c]];
    printf("EDGE array-off active=%d host=%d\n",[c isActive],has(root,c));
    [root removeLayoutGuide:g];
    id safe=[a safeAreaLayoutGuide];
    printf("EDGE safe owner=%d same=%d\n",[safe owningView]==a,safe==[a safeAreaLayoutGuide]);
} }
