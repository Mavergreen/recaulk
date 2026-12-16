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

/* spec: PROVENANCE.md "Initial path delivery" -- one cost snapshot, queued before
 * cancellation. The caller sets the queue and handlers before starting. */
@interface RecaulkPathMonitor : NSObject {
@public
    dispatch_queue_t queue;
    void (^cancelHandler)(void);
    void (^updateHandler)(void *);
    dispatch_group_t delivery;
    BOOL cancelled;
}
@end
@implementation RecaulkPathMonitor
- (void)dealloc {
    if (delivery) dispatch_release(delivery);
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
EXPORT void nw_path_monitor_set_update_handler(void *m, void (^handler)(void *)) {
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
EXPORT void nw_path_monitor_start(void *m) {
    RecaulkPathMonitor *p = [monitor(m) retain];
    if (!p) return;
    @synchronized (p) {
        if (!p->cancelled && !p->delivery && p->queue && p->updateHandler) {
            p->delivery = dispatch_group_create();
            void (^update)(void *) = p->updateHandler;
            dispatch_group_async(p->delivery, p->queue, ^{
                /* The handler borrows a retainable object. Both supported cost flags are constant. */
                NSObject *path = [[NSObject alloc] init];
                update(path);
                [path release];
            });
            [p->updateHandler release];
            p->updateHandler = nil;
        }
    }
    [p release];
}
EXPORT void nw_path_monitor_cancel(void *m) {
    RecaulkPathMonitor *p = [monitor(m) retain];
    if (!p) return;
    @synchronized (p) {
        if (!p->cancelled) {
            p->cancelled = YES;
            if (p->cancelHandler && p->queue) {
                /* Even on a concurrent queue cancellation waits for the callback to return. */
                if (p->delivery) dispatch_group_notify(p->delivery, p->queue, p->cancelHandler);
                else dispatch_async(p->queue, p->cancelHandler);
            }
            [p->cancelHandler release];
            p->cancelHandler = nil;
            [p->updateHandler release];
            p->updateHandler = nil;
        }
    }
    [p release];
}
EXPORT bool nw_path_is_expensive(void *path) { (void)path; return false; }
EXPORT bool nw_path_is_constrained(void *path) { (void)path; return false; }
EXPORT void *nw_retain(void *obj) { return [(id)obj retain]; }
EXPORT void nw_release(void *obj) { [(id)obj release]; }
