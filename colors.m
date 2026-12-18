#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <dlfcn.h>
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 101200
@interface NSColor (Probe)
+ (NSColor *)colorWithColorSpace:(NSColorSpace *)space hue:(CGFloat)h saturation:(CGFloat)s brightness:(CGFloat)v alpha:(CGFloat)a;
@end
#endif
static NSColor *trial(NSColorSpace *space,CGFloat h,CGFloat s,CGFloat v,CGFloat a) {
    NSColor *c=[NSColor colorWithCalibratedHue:h saturation:s brightness:v alpha:a];
    CGFloat components[]={c.redComponent,c.greenComponent,c.blueComponent,c.alphaComponent};
    return [NSColor colorWithColorSpace:space components:components count:4];
}
int main(int argc,char **argv) { @autoreleasepool {
    setbuf(stdout,NULL);
    if(argc>1 && !dlopen(argv[1],RTLD_NOW|RTLD_LOCAL)) return 2;
    SEL sel=@selector(colorWithColorSpace:hue:saturation:brightness:alpha:);
    Method m=class_getClassMethod(NSColor.class,sel);
    printf("CHECK method=%s\n",m?method_getTypeEncoding(m):"absent");
    CGFloat cases[][4]={{0,1,1,1},{0.1,0.8,0.9,0.7},{1,1,1,1},{.25,.5,.5,.25},{.8,0,.5,1},{-.1,.5,.6,1},{1.1,1,1,.3},{.6,2,1,1},{.6,1,2,1},{.6,1,1,2},{.3,-.2,.9,.5},{.3,.4,-.5,-.5}};
    NSColorSpace *spaces[]={NSColorSpace.sRGBColorSpace,NSColorSpace.genericRGBColorSpace,NSColorSpace.deviceRGBColorSpace,NSColorSpace.genericGrayColorSpace,NSColorSpace.genericCMYKColorSpace,nil};
    for (int k=0;k<6;k++) for(int i=0;i<(k<3?12:1);i++){
        CGFloat *f=cases[i];
        @try {
            NSColor *c=m?[NSColor colorWithColorSpace:spaces[k] hue:f[0] saturation:f[1] brightness:f[2] alpha:f[3]]:trial(spaces[k],f[0],f[1],f[2],f[3]);
            if(!c||c.colorSpace.colorSpaceModel!=NSRGBColorSpaceModel) printf("CHECK %d %d nil=%d nonrgb\n",k,i,!c);
            else printf("CHECK %d %d match=%d %.8f %.8f %.8f %.8f\n",k,i,c.colorSpace==spaces[k],c.redComponent,c.greenComponent,c.blueComponent,c.alphaComponent);
        } @catch(NSException *ex){printf("CHECK %d %d exception=%s\n",k,i,ex.name.UTF8String);}
    }
} }
