#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <dlfcn.h>
@interface NSView (Probe)
- (NSSize)sizeThatFits:(NSSize)size;
@end
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 101200
@interface NSColor (Probe)
+ (NSColor *)colorWithColorSpace:(NSColorSpace *)s hue:(CGFloat)h saturation:(CGFloat)sat brightness:(CGFloat)v alpha:(CGFloat)a;
+ (NSColor *)colorWithDisplayP3Red:(CGFloat)red green:(CGFloat)green blue:(CGFloat)blue alpha:(CGFloat)a;
@end
@interface NSImage (Probe)
@property NSEdgeInsets capInsets;
@property NSInteger resizingMode;
@end
@interface NSScrollView (Probe)
@property NSEdgeInsets contentInsets;
@property NSEdgeInsets scrollerInsets;
@property BOOL automaticallyAdjustsContentInsets;
@end
@interface NSStackView (Probe)
- (void)addArrangedSubview:(NSView *)v;
- (void)removeArrangedSubview:(NSView *)v;
@property(readonly) NSArray *arrangedSubviews;
@property BOOL detachesHiddenViews;
@end
#endif
@interface ReverseView:NSView
@end
@implementation ReverseView
- (BOOL)isFlipped { return YES; }
@end
static void size(NSView *v, const char *name) {
    if (![v respondsToSelector:@selector(sizeThatFits:)]) {printf("CHECK %s absent\n",name);return;}
    for(int i=0;i<3;i++){
        NSSize s=[v sizeThatFits:i==0?NSMakeSize(45,5000):i==1?NSMakeSize(10,5):NSZeroSize];
        printf("CHECK %s %d %.2f %.2f\n",name,i,s.width,s.height);
    }
}
static void sizes(void) {
    size([NSView new],"empty");
    size([[NSView alloc]initWithFrame:NSMakeRect(0,0,23,17)],"view");
    size([[NSControl alloc]initWithFrame:NSMakeRect(0,0,23,17)],"control");
    NSTextField *label=[NSTextField new];[label setStringValue:@"some long words to wrap"];[label.cell setWraps:YES];
    size(label,"label");
}
static void color(void) {
    if (![NSColor respondsToSelector:@selector(colorWithColorSpace:hue:saturation:brightness:alpha:)]) {puts("CHECK color absent");return;}
    for (NSColorSpace *space in @[[NSColorSpace sRGBColorSpace],[NSColorSpace genericRGBColorSpace]]) {
        NSColor *c=[NSColor colorWithColorSpace:space hue:0.1 saturation:0.8 brightness:0.9 alpha:0.7];
        printf("CHECK hsb srgb=%d match=%d %.5f %.5f %.5f %.5f\n",space==[NSColorSpace sRGBColorSpace],c.colorSpace==space,c.redComponent,c.greenComponent,c.blueComponent,c.alphaComponent);
    }
    NSColor *p=[NSColor colorWithDisplayP3Red:0.75 green:0.35 blue:0.25 alpha:1];
    NSColor *c=[p colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    printf("CHECK p3 srgb=%d %.5f %.5f %.5f\n",p.colorSpace==NSColorSpace.sRGBColorSpace,c.redComponent,c.greenComponent,c.blueComponent);
}
static NSBitmapImageRep *bitmap(int w) {
    return [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:3 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
}
static void image(void) {
    NSBitmapImageRep *source=bitmap(6);
    for(int x=0;x<6;x++)for(int y=0;y<3;y++)[source setColor:x<2?NSColor.redColor:x<4?NSColor.greenColor:NSColor.blueColor atX:x y:y];
    NSImage *img=[[NSImage alloc]initWithSize:NSMakeSize(6,3)];[img addRepresentation:source];
    if(![img respondsToSelector:@selector(capInsets)]){puts("CHECK image absent");return;}
    for(int i=0;i<3;i++){
        if(i){img.capInsets=NSEdgeInsetsMake(0,2,0,2);img.resizingMode=i-1;}
        NSImage *copy=[img copy];
        printf("CHECK image %d inset=%g mode=%ld copy=%g/%ld row=",i,img.capInsets.left,(long)img.resizingMode,copy.capInsets.left,(long)copy.resizingMode);
        NSBitmapImageRep *dest=bitmap(12);
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithBitmapImageRep:dest];
        [NSGraphicsContext.currentContext setImageInterpolation:NSImageInterpolationNone];
        [img drawInRect:NSMakeRect(0,0,12,3) fromRect:NSMakeRect(0,0,6,3) operation:NSCompositeCopy fraction:1];
        [NSGraphicsContext restoreGraphicsState];
        for(int x=0;x<12;x++){
            NSUInteger v[4]={0};[dest getPixel:v atX:x y:1];putchar(!v[3]?'-':v[0]>v[1]&&v[0]>v[2]?'R':v[1]>v[2]?'G':'B');
        }
        puts("");
    }
}
static void scroll(void){
    for(int flip=0;flip<2;flip++){
        NSScrollView *v=[[NSScrollView alloc]initWithFrame:NSMakeRect(0,0,100,80)];
        if(![v respondsToSelector:@selector(contentInsets)]){puts("CHECK scroll absent");return;}
        v.documentView=[[(flip?[ReverseView class]:[NSView class]) alloc]initWithFrame:NSMakeRect(0,0,200,160)];
        BOOL initial=v.automaticallyAdjustsContentInsets;
        v.automaticallyAdjustsContentInsets=NO;
        v.contentInsets=NSEdgeInsetsMake(3,5,7,9);v.scrollerInsets=NSEdgeInsetsMake(1,2,3,4);
        [v tile];[v layoutSubtreeIfNeeded];
        NSRect f=v.contentView.frame,b=v.contentView.bounds;
        printf("CHECK scroll %d auto=%d top=%g right=%g frame=%g/%g/%g/%g bounds=%g/%g\n",flip,initial,v.contentInsets.top,v.scrollerInsets.right,f.origin.x,f.origin.y,f.size.width,f.size.height,b.origin.x,b.origin.y);
    }
}
static void stack(void) {
    NSStackView *s=[[NSStackView alloc]initWithFrame:NSMakeRect(0,0,100,50)];
    if(![s respondsToSelector:@selector(addArrangedSubview:)]){puts("CHECK stack absent");return;}
    NSView *v=[[NSView alloc]initWithFrame:NSMakeRect(0,0,20,20)];
    [s addArrangedSubview:v];
    for(int i=0;i<5;i++){
        if(i==2)s.detachesHiddenViews=NO;
        v.hidden=i==1||i==2;
        if(i==4)[s removeArrangedSubview:v];
        [s layoutSubtreeIfNeeded];
        printf("CHECK stack %d detach=%d parent=%d arranged=%d mask=%d\n",i,s.detachesHiddenViews,v.superview==s,[s.arrangedSubviews containsObject:v],v.translatesAutoresizingMaskIntoConstraints);
    }
}
int main(int argc,char **argv){@autoreleasepool{
    setbuf(stdout,NULL);
    if(argc>2&&!dlopen(argv[2],RTLD_NOW|RTLD_LOCAL)){puts(dlerror());return 2;}
    [NSApplication sharedApplication];
    if(argc<2)return 2;
    if(!strcmp(argv[1],"size"))sizes();
    if(!strcmp(argv[1],"color"))color();
    if(!strcmp(argv[1],"image"))image();
    if(!strcmp(argv[1],"scroll"))scroll();
    if(!strcmp(argv[1],"stack"))stack();
}}
