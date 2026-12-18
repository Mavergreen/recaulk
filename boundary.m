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
    CGFloat hues[]={-2,-1,-.9,-.2,-1./6,-.16,-.001,0,1./6,2./6,3./6,4./6,5./6,.9999999,1,1.000001,1.16,1.2,2,10};
    for(int k=0;k<2;k++)for(unsigned i=0;i<sizeof(hues)/sizeof(hues[0]);i++){
        NSColor *c=[NSColor colorWithColorSpace:NSColorSpace.sRGBColorSpace hue:hues[i] saturation:k?0:.8 brightness:.9 alpha:.7];
        printf("CHECK %d %.8f %.8f %.8f %.8f\n",k,hues[i],c.redComponent,c.greenComponent,c.blueComponent);
    }
} }
