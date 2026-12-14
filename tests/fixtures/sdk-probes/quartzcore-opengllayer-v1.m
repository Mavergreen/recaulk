#define RECAULK_OBJC_PROVIDER_opengl_layer 1
#import <QuartzCore/QuartzCore.h>
void probe(CAOpenGLLayer *layer) {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    layer.colorspace = space;
    CGColorSpaceRelease(layer.colorspace == space ? space : NULL);
}
