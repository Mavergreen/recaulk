#import <Cocoa/Cocoa.h>
#include <dlfcn.h>
#include <stdio.h>
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 101000
@interface NSImage (Probe)
@property NSEdgeInsets capInsets;
@property NSInteger resizingMode;
@end
#endif
static NSBitmapImageRep *strip(void) {
    NSBitmapImageRep *rep=[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:6 pixelsHigh:5 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    for(int x=0;x<6;x++) for(int y=0;y<5;y++)
        [rep setColor:x<2?NSColor.redColor:x<4?NSColor.greenColor:NSColor.blueColor atX:x y:y];
    return rep;
}
static void sample(NSImage *img,const char *kind) {
    unsigned char row[5][12][4]={0};
    CGColorSpaceRef space=CGColorSpaceCreateDeviceRGB();
    CGContextRef c=CGBitmapContextCreate(row,12,5,8,48,space,kCGImageAlphaPremultipliedLast|kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithGraphicsPort:c flipped:NO]];
    [NSGraphicsContext.currentContext setImageInterpolation:NSImageInterpolationNone];
    [img drawInRect:NSMakeRect(0,0,12,5) fromRect:NSMakeRect(0,0,6,5) operation:NSCompositeCopy fraction:1];
    [NSGraphicsContext restoreGraphicsState];
    CGContextFlush(c);
    CGContextRelease(c);
    printf("PIXEL %s cap=%g mode=%ld row=",kind,img.capInsets.left,(long)img.resizingMode);
    for(int x=0;x<12;x++){
        unsigned char *v=row[2][x];
        putchar(!v[3]?'-':v[0]>v[1]&&v[0]>v[2]?'R':v[1]>v[2]?'G':'B');
    }
    puts("");
}
int main(int argc,char **argv) { @autoreleasepool {
    setbuf(stdout,NULL);
    if(argc>1&&!dlopen(argv[1],RTLD_NOW|RTLD_LOCAL))return 2;
    [NSApplication sharedApplication];
    for(int i=0;i<3;i++){
        NSImage *img=[[NSImage alloc]initWithSize:NSMakeSize(6,5)];
        [img addRepresentation:strip()];
        if(i){img.capInsets=NSEdgeInsetsMake(1,2,1,2);img.resizingMode=i-1;}
        sample(img,"original");sample([img copy],"copy");
    }
} }
