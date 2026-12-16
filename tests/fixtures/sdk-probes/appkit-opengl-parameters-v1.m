#import <AppKit/AppKit.h>
_Static_assert(NSOpenGLContextParameterSwapInterval == 222, "swap interval");
_Static_assert(NSOpenGLContextParameterSurfaceOpacity == 236, "surface opacity");
void probe(NSOpenGLContext *context, GLint *value) {
    [context setValues:value forParameter:NSOpenGLContextParameterSwapInterval];
    [context setValues:value forParameter:NSOpenGLContextParameterSurfaceOpacity];
}
