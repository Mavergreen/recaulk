#import <Cocoa/Cocoa.h>
#include <dlfcn.h>
#include <stdio.h>
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 101100
@interface NSObject (LayoutProbe)
-(id)widthAnchor;
-(id)constraintEqualToAnchor:(id)a multiplier:(CGFloat)m constant:(CGFloat)c;
-(id)constraintGreaterThanOrEqualToAnchor:(id)a constant:(CGFloat)c;
-(void)setActive:(BOOL)v;
-(BOOL)isActive;
-(void)addLayoutGuide:(id)g;
-(void)removeLayoutGuide:(id)g;
-(id)owningView;
@end
#endif
static void report(NSLayoutConstraint *c,NSView *root,const char *op) {
 printf("LAYOUT %s active=%d installed=%d\n",op,c.isActive,[root.constraints containsObject:c]);
}
int main(int argc,char **argv){@autoreleasepool{
 setbuf(stdout,NULL);
 if(argc>1&&!dlopen(argv[1],RTLD_LOCAL|RTLD_NOW)){puts(dlerror());return 1;}
 printf("LAYOUT anchor=%d active=%d guide=%d\n",[NSView instancesRespondToSelector:@selector(widthAnchor)],[NSLayoutConstraint instancesRespondToSelector:@selector(isActive)],!!NSClassFromString(@"NSLayoutGuide"));
 if(![NSView instancesRespondToSelector:@selector(widthAnchor)])return 0;
 [NSApplication sharedApplication];
 __weak NSView *weak=nil;
 @autoreleasepool{
 NSView *root=[NSView new],*a=[NSView new],*b=[NSView new],*nested=[NSView new];
 weak=root;[root addSubview:nested];[nested addSubview:a];[root addSubview:b];
 NSLayoutConstraint *c=[[a widthAnchor]constraintEqualToAnchor:[b widthAnchor] multiplier:2 constant:5];
 NSLayoutConstraint *ge=[[a widthAnchor]constraintGreaterThanOrEqualToAnchor:[b widthAnchor] constant:7];
 printf("LAYOUT same=%d relation=%ld multiplier=%g constant=%g ge=%ld offset=%g\n",[a widthAnchor]==[a widthAnchor],(long)c.relation,c.multiplier,c.constant,(long)ge.relation,ge.constant);
 report(c,root,"before");[c setActive:YES];report(c,root,"activate");[c setActive:YES];report(c,root,"repeat");
 [c setActive:NO];report(c,root,"deactivate");
 [root addConstraint:c];report(c,root,"legacy-add");[root removeConstraint:c];report(c,root,"legacy-remove");
 id guide=[NSClassFromString(@"NSLayoutGuide") new];NSInteger n=root.subviews.count;
 [root addLayoutGuide:guide];printf("LAYOUT owner=%d subviews=%ld\n",[guide owningView]==root,(long)root.subviews.count-n);
 [root removeLayoutGuide:guide];printf("LAYOUT detached=%d subviews=%ld\n",![guide owningView],(long)root.subviews.count-n);
 }
 printf("LAYOUT released=%d\n",!weak);
}}
