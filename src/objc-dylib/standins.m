/* libRecaulkObjC.dylib's stand-in classes for later frameworks' classes a binary built for a later macOS subclasses
 * or names (README.md "libRecaulkObjC.dylib"). Each is exported under its own Recaulk name and, by the dylib's link
 * (build/objc-dylib-aliases.txt), under the class it stands in for, so a binary's binds to that class find it; its
 * run-time name stays its own, so it never collides with the system's class on a macOS that has one.
 *
 * CAMetalLayer (QuartzCore, 10.11) is a CALayer with nothing added, and the Metal descriptors (10.11) are NSObjects
 * with nothing added: with no Metal device on 10.9 (MTLCreateSystemDefaultDevice is nil), a Metal renderer is never
 * chosen, so nothing reaches past the class itself. */
#import <QuartzCore/QuartzCore.h>

#define EXPORT __attribute__((visibility("default")))

/* spec: README.md "Stand-in classes" -- NSAccessibilityElement's stand-in is libRecaulkAppKit.dylib's shim, which keeps
 * its own name only; this subclass, with nothing of its own, is what the dylib exports under AppKit's name, so a
 * subclass bound to it inherits the shim's methods on 10.9 and AppKit's where the shim is re-parented (ld64.lld
 * cannot alias the shim's symbols across the re-export) */
/* spec: src/include/recaulk/accessibility-element.h -- the shim's own declaration; that header is not included, as
 * src/include also holds Recaulk's wrappers of system headers */
@interface RecaulkAccessibilityElement : NSObject
@end
EXPORT @interface RecaulkObjCAccessibilityElement : RecaulkAccessibilityElement
@end
@implementation RecaulkObjCAccessibilityElement
@end
EXPORT @interface RecaulkMetalLayer : CALayer
@end
@implementation RecaulkMetalLayer
@end
EXPORT @interface RecaulkMTLTextureDescriptor : NSObject
@end
@implementation RecaulkMTLTextureDescriptor
@end
EXPORT @interface RecaulkMTLDepthStencilDescriptor : NSObject
@end
@implementation RecaulkMTLDepthStencilDescriptor
@end
EXPORT @interface RecaulkMTLRenderPassDescriptor : NSObject
@end
@implementation RecaulkMTLRenderPassDescriptor
@end
EXPORT @interface RecaulkMTLRenderPipelineDescriptor : NSObject
@end
@implementation RecaulkMTLRenderPipelineDescriptor
@end
EXPORT @interface RecaulkMTLSamplerDescriptor : NSObject
@end
@implementation RecaulkMTLSamplerDescriptor
@end
