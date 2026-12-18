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
    NSView *root=[NSView new], *a=[NSView new], *b=[NSView new], *nest=[NSView new];
    [root addSubview:nest]; [nest addSubview:a]; [nest addSubview:b];
    printf("EDGE anchor same=%d axes=%d items=%d baselines=%d\n",[a widthAnchor]==[a widthAnchor],
        [a widthAnchor]!=[a heightAnchor],[a widthAnchor]!=[b widthAnchor],[a firstBaselineAnchor]!=[a lastBaselineAnchor]);
    NSLayoutConstraint *single=[[a widthAnchor] constraintEqualToConstant:15];
    [single setActive:YES]; [single setActive:YES];
    printf("EDGE single active=%d own=%d\n",[single isActive],has(a,single));
    [single setActive:NO]; [single setActive:NO];
    printf("EDGE single-off active=%d own=%d\n",[single isActive],has(a,single));
    NSLayoutConstraint *c=[[a widthAnchor] constraintEqualToAnchor:[b widthAnchor]];
    [root addConstraint:c];
    printf("EDGE legacy active=%d root=%d\n",[c isActive],has(root,c));
    [c setActive:NO];
    printf("EDGE legacy-off active=%d root=%d\n",[c isActive],has(root,c));
    if (has(root,c)) [root removeConstraint:c];
    [c setActive:YES];
    printf("EDGE pair active=%d nested=%d\n",[c isActive],has(nest,c));
    [b removeFromSuperview];
    printf("EDGE detach active=%d nested=%d\n",[c isActive],has(nest,c));
    [root addSubview:b]; [c setActive:YES];
    printf("EDGE move active=%d root=%d\n",[c isActive],has(root,c));
    [c setActive:NO]; [b removeFromSuperview]; activate(c,"unrelated");
    id g=[NSClassFromString(@"NSLayoutGuide") new];
    [root addLayoutGuide:g]; [root addLayoutGuide:g];
    printf("EDGE guide same=%d owner=%d count=%ld extra=%ld\n",[g widthAnchor]==[g widthAnchor],
        [g owningView]==root,(long)([root respondsToSelector:@selector(layoutGuides)]?[root layoutGuides].count:99),(long)root.subviews.count-1);
    NSLayoutConstraint *gc=[[g widthAnchor] constraintEqualToConstant:15];
    activate(gc,"guide-on"); printf("EDGE guide-root=%d\n",has(root,gc));
    [root removeLayoutGuide:g];
    printf("EDGE guide-off active=%d owner=%d\n",[gc isActive],[g owningView]!=nil);
    activate(gc,"detached-guide");
    __weak id weakGuide=nil; __weak NSView *weakOwner=nil;
    @autoreleasepool {
        NSView *owner=[NSView new]; weakOwner=owner;
        @autoreleasepool {
            id other=[NSClassFromString(@"NSLayoutGuide") new]; weakGuide=other;
            [owner addLayoutGuide:other];
        }
        printf("EDGE retained=%d owner=%d\n",weakGuide!=nil,[weakGuide owningView]==owner);
    }
    printf("EDGE released=%d owner-released=%d\n",weakGuide==nil,weakOwner==nil);
} }
