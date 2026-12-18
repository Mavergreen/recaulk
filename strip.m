#import <Cocoa/Cocoa.h>
#include <dlfcn.h>
#include <stdio.h>
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 101000
@interface NSImage (Probe)
@property NSEdgeInsets capInsets;
@property NSInteger resizingMode;
@end
#endif
static NSImage *strip(void) {
    CGColorSpaceRef space=CGColorSpaceCreateDeviceRGB();
    CGContextRef c=CGBitmapContextCreate(NULL,6,5,8,0,space,kCGImageAlphaPremultipliedLast|kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    for(int i=0;i<3;i++){
        CGContextSetRGBFillColor(c,i==0,i==1,i==2,1);
        CGContextFillRect(c,CGRectMake(2*i,0,2,5));
    }
    CGImageRef source=CGBitmapContextCreateImage(c);
    NSImage *img=[[NSImage alloc]initWithCGImage:source size:NSMakeSize(6,5)];
    CGImageRelease(source);
    CGContextRelease(c);
    return img;
}
static void sample(NSImage *img,const char *kind) {
    unsigned char row[5][12][4]={0};
    CGColorSpaceRef space=CGColorSpaceCreateDeviceRGB();
    CGContextRef c=CGBitmapContextCreate(row,12,5,8,48,space,kCGImageAlphaPremultipliedLast|kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithGraphicsPort:c flipped:NO]];
    [NSGraphicsContext.currentContext setImageInterpolation:NSImageInterpolationNone];
    CGContextSetRGBFillColor(c,1,1,1,1);
    CGContextFillRect(c,CGRectMake(0,0,12,5));
    CGContextDrawImage(c,CGRectMake(0,0,12,5),[img CGImageForProposedRect:NULL context:nil hints:nil]);
    printf("PIXEL control alpha=%d red=%d green=%d blue=%d\n",row[2][0][3],row[2][0][0],row[2][6][1],row[2][11][2]);
    CGContextClearRect(c,CGRectMake(0,0,12,5));
    [img drawInRect:NSMakeRect(0,0,12,5) fromRect:NSMakeRect(0,0,6,5) operation:NSCompositeSourceOver fraction:1 respectFlipped:YES hints:nil];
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
        NSImage *img=strip();
        if(i){img.capInsets=NSEdgeInsetsMake(1,2,1,2);img.resizingMode=i-1;}
        sample(img,"original");sample([img copy],"copy");
    }
} }
