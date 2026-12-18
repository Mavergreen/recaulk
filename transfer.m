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
    [NSApplication sharedApplication];
    NSView *a=[NSView new], *b=[NSView new];
    id g=[NSClassFromString(@"NSLayoutGuide") new];
    __weak id held;
    @autoreleasepool { held=[a widthAnchor]; }
    printf("EDGE cached=%d\n",held!=nil);
    [a addLayoutGuide:g];
    @try { [b removeLayoutGuide:g]; printf("EDGE wrong-owner=%d\n",[g owningView]==a); }
    @catch (NSException *ex) { printf("EDGE wrong exception=%s\n",ex.name.UTF8String); }
    [a addLayoutGuide:g];
    NSLayoutConstraint *gc=[[g widthAnchor] constraintEqualToConstant:15];
    [gc setActive:YES];
    @try { [b addLayoutGuide:g]; printf("EDGE transfer a=%lu b=%lu owned=%d active=%d\n",(unsigned long)[a layoutGuides].count,(unsigned long)[b layoutGuides].count,[g owningView]==b,[gc isActive]); }
    @catch (NSException *ex) { printf("EDGE transfer exception=%s\n",ex.name.UTF8String); }
    @try { [g setOwningView:a]; printf("EDGE setter a=%lu b=%lu owned=%d\n",(unsigned long)[a layoutGuides].count,(unsigned long)[b layoutGuides].count,[g owningView]==a); }
    @catch (NSException *ex) { printf("EDGE setter exception=%s\n",ex.name.UTF8String); }
    [a removeLayoutGuide:g]; [b removeLayoutGuide:g];
    @try { [a addLayoutGuide:g]; [gc setActive:YES]; printf("EDGE reattach active=%d host=%d\n",[gc isActive],has(a,gc)); }
    @catch (NSException *ex) { printf("EDGE reattach exception=%s\n",ex.name.UTF8String); }
    __weak NSView *weakView;
    id anchor;
    @autoreleasepool { NSView *v=[NSView new]; weakView=v; anchor=[v widthAnchor]; }
    printf("EDGE anchor-retains=%d anchor=%d\n",weakView!=nil,anchor!=nil);
} }
