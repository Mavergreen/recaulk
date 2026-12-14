/* libRecaulkObjC.dylib's C and data back-fills for later frameworks' names a binary built for a later macOS imports
 * (README.md "libRecaulkObjC.dylib"). Each is what 10.9 can do, or what a Mac without the framework's hardware
 * answers. Built manual-retain-release, as librecaulk-objc.a is. */
#import <AppKit/AppKit.h>
#include <dispatch/dispatch.h>

#define EXPORT __attribute__((visibility("default")))

/* spec: MacOSX11.3.sdk CGColor.h (10.11) -- a copy of color matched to space, or NULL; 10.9's NSColor converts through
 * ColorSync as CoreGraphics' own matching does (the rendering intent and options have no 10.9 counterpart there).
 * A color already in space is copied as it is; a pattern color, or one ColorSync cannot match, is NULL. */
EXPORT CGColorRef CGColorCreateCopyByMatchingToColorSpace(CGColorSpaceRef space, CGColorRenderingIntent intent,
                                                          CGColorRef color, CFDictionaryRef options) {
    (void)intent;
    (void)options;
    if (!space || !color) return NULL;
    CGColorSpaceRef from = CGColorGetColorSpace(color);
    if (!from || CGColorSpaceGetModel(from) == kCGColorSpaceModelPattern
        || CGColorSpaceGetModel(space) == kCGColorSpaceModelPattern) return NULL;
    if (CFEqual(from, space)) return CGColorCreateCopy(color);
    CGColorRef out = NULL;
    @autoreleasepool {
        NSColorSpace *target = [[[NSColorSpace alloc] initWithCGColorSpace:space] autorelease];
        NSColor *matched = target ? [[NSColor colorWithCGColor:color] colorUsingColorSpace:target] : nil;
        if (matched) out = CGColorRetain([matched CGColor]);
    }
    return out;
}

/* spec: MacOSX11.3.sdk NSPasteboard.h (10.13) -- "Equivalent to kUTTypeURL" and kUTTypeFileURL, the UTIs 10.9's
 * pasteboard already carries URLs under (an NSURL written to a 10.9 pasteboard is public.url) */
EXPORT NSString *const NSPasteboardTypeURL = @"public.url";
EXPORT NSString *const NSPasteboardTypeFileURL = @"public.file-url";
/* spec: MacOSX11.3.sdk NSAccessibility.h (10.10), posted on NSWorkspace's notification center when a display option
 * changes. platform: 10.9 has none of those options (reduce transparency, increase contrast and differentiate without
 * color came with 10.10), so nothing posts it; the name is the notification's own, as AppKit names its notifications. */
EXPORT NSString *const NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification =
    @"NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification";

/* spec: MacOSX11.3.sdk MTLDevice.h (10.11) -- nil, and an empty list, as on a Mac with no Metal device: 10.9 has no
 * Metal. Both are NS_RETURNS_RETAINED. */
EXPORT id MTLCreateSystemDefaultDevice(void) { return nil; }
EXPORT NSArray *MTLCopyAllDevices(void) { return [[NSArray alloc] init]; }

/* spec: MacOSX11.3.sdk simd/matrix.h (10.10) -- extern const simd_float4x4, four 16-byte columns */
typedef float recaulk_float4 __attribute__((ext_vector_type(4)));
typedef struct { recaulk_float4 columns[4]; } recaulk_float4x4;
EXPORT const recaulk_float4x4 matrix_identity_float4x4 = {
    { { 1, 0, 0, 0 }, { 0, 1, 0, 0 }, { 0, 0, 1, 0 }, { 0, 0, 0, 1 } } };

/* Network's path monitor (MacOSX11.3.sdk Network/path_monitor.h, 10.14): one that never reports a path, as 10.9 has
 * no Network framework to watch with. The monitor is an Objective-C object, as Network's are (OS_OBJECT), so ARC's
 * objc_release and nw_release both free it. The queue and handlers it is given are kept until it is freed; cancel calls
 * the cancel handler on the queue, as Network's does once cancellation completes, and the update handler never runs. */
@interface RecaulkPathMonitor : NSObject {
@public
    dispatch_queue_t queue;
    void (^cancelHandler)(void);
    id updateHandler;
    BOOL cancelled;
}
@end
@implementation RecaulkPathMonitor
- (void)dealloc {
    if (queue) dispatch_release(queue);
    [cancelHandler release];
    [updateHandler release];
    [super dealloc];
}
@end

static RecaulkPathMonitor *monitor(void *m) {
    return [(id)m isKindOfClass:[RecaulkPathMonitor class]] ? (RecaulkPathMonitor *)m : nil;
}
EXPORT void *nw_path_monitor_create(void) { return [[RecaulkPathMonitor alloc] init]; }
EXPORT void nw_path_monitor_set_queue(void *m, dispatch_queue_t q) {
    RecaulkPathMonitor *p = monitor(m);
    if (!p || !q) return;
    dispatch_retain(q);
    if (p->queue) dispatch_release(p->queue);
    p->queue = q;
}
EXPORT void nw_path_monitor_set_update_handler(void *m, id handler) {
    RecaulkPathMonitor *p = monitor(m);
    if (!p) return;
    id copy = [handler copy];
    [p->updateHandler release];
    p->updateHandler = copy;
}
EXPORT void nw_path_monitor_set_cancel_handler(void *m, void (^handler)(void)) {
    RecaulkPathMonitor *p = monitor(m);
    if (!p) return;
    void (^copy)(void) = [handler copy];
    [p->cancelHandler release];
    p->cancelHandler = copy;
}
EXPORT void nw_path_monitor_start(void *m) { (void)m; }
EXPORT void nw_path_monitor_cancel(void *m) {
    RecaulkPathMonitor *p = monitor(m);
    if (!p || p->cancelled) return;
    p->cancelled = YES;
    if (p->cancelHandler && p->queue) dispatch_async(p->queue, p->cancelHandler);
    /* the handlers go now, not at the monitor's dealloc: one that captures the monitor would otherwise keep it, and
     * itself, forever (dispatch_async holds its own copy of the cancel handler until it has run) */
    [p->cancelHandler release];
    p->cancelHandler = nil;
    [p->updateHandler release];
    p->updateHandler = nil;
}
/* spec: MacOSX11.3.sdk Network/path.h -- a path is never handed out, so these answer for none: not expensive, not
 * constrained; Network/nw_object.h's retain and release, for a caller managing the monitor by hand */
EXPORT bool nw_path_is_expensive(void *path) { (void)path; return false; }
EXPORT bool nw_path_is_constrained(void *path) { (void)path; return false; }
EXPORT void *nw_retain(void *obj) { return [(id)obj retain]; }
EXPORT void nw_release(void *obj) { [(id)obj release]; }
