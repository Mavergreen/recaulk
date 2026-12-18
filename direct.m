#import <Cocoa/Cocoa.h>
#include <dlfcn.h>
#include <stdio.h>
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 101100
@interface NSObject (LayoutProbe)
- (id)widthAnchor;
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
- (void)setOwningView:(id)owner;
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

    NSView *a=[NSView new], *b=[NSView new];
    id g=[NSClassFromString(@"NSLayoutGuide") new];
    [g setOwningView:a];
    NSLayoutConstraint *c=[[g widthAnchor] constraintEqualToConstant:15];
    [c setActive:YES];
    [a removeLayoutGuide:g];
    printf("DIRECT owner=%d installed=%d subviews=%lu\n",[g owningView]!=nil,has(a,c),(unsigned long)a.subviews.count);
} }
