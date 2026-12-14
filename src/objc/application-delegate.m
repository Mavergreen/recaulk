/* NSApp's delegate is zeroed when it deallocates, as 10.12's weak delegate property is. Before 10.12 NSApplication's
 * delegate is assign: a delegate released while NSApp still names it leaves AppKit messaging freed memory (JavaFX's
 * glass releases its delegate, and AppKit's last-window-closed check then crashes). Behind its own root,
 * ___recaulk_objc_activate_application_delegate, which adds no method and replaces none: it observes NSApp's
 * "delegate" key, whose automatic KVO notifications AppKit's own setter posts (measured on 10.9.5), and hangs a
 * sentinel associated object on each new delegate; the delegate's deallocation releases the sentinel, whose dealloc
 * clears NSApp's delegate if NSApp still names that pointer. NSApp does not exist when the image loads, so the root
 * waits for NSApplicationWillFinishLaunchingNotification unless NSApp already exists; the initial value is observed
 * too. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include "pin-self.h"

static char sentinel_key;
static char observing_key;

@interface RecaulkApplicationDelegateSentinel : NSObject {
@public
    __unsafe_unretained id watched;
}
@end
/* clears NSApp's delegate if it is still the given pointer; the pointer is compared, never messaged */
static void clear_if_still(void *gone) {
    NSApplication *app = NSApp;
    if (app && (void *)[app delegate] == gone) [app setDelegate:nil];
}
@implementation RecaulkApplicationDelegateSentinel
/* platform: runs while the delegate deallocates (objc_destructInstance releases its associated objects), on the thread
 * that released it. AppKit's delegate is the main thread's, so off it the clear is sent to the main queue with the
 * saved pointer: until it runs, NSApp names freed memory, a window README.md "libRecaulkObjC.dylib" notes */
- (void)dealloc {
    if ([NSThread isMainThread]) clear_if_still((void *)watched);
    else dispatch_async_f(dispatch_get_main_queue(), (void *)watched, clear_if_still);
    [super dealloc];
}
@end

@interface RecaulkApplicationDelegateObserver : NSObject
@end
@implementation RecaulkApplicationDelegateObserver
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change
                       context:(void *)context {
    if (context != &observing_key) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    NSObject *delegate = [change objectForKey:NSKeyValueChangeNewKey];
    if (!delegate || delegate == [NSNull null] || objc_getAssociatedObject(delegate, &sentinel_key)) return;
    RecaulkApplicationDelegateSentinel *s = [[RecaulkApplicationDelegateSentinel alloc] init];
    s->watched = delegate;
    objc_setAssociatedObject(delegate, &sentinel_key, s, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [s release];
}
- (void)observe {
    NSApplication *app = NSApp;
    if (!app || objc_getAssociatedObject(app, &observing_key)) return;
    objc_setAssociatedObject(app, &observing_key, self, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [app addObserver:self forKeyPath:@"delegate"
             options:NSKeyValueObservingOptionInitial | NSKeyValueObservingOptionNew context:&observing_key];
}
- (void)willFinishLaunching:(NSNotification *)note {
    (void)note;
    [self observe];
}
@end

__attribute__((noinline)) void __recaulk_objc_activate_application_delegate(void) {
    /* spec: AppKit release notes for 10.12 -- NSApplication's delegate became a weak property (AppKit 1504) */
    if (NSAppKitVersionNumber >= 1504) return;
    RecaulkApplicationDelegateObserver *o = [[RecaulkApplicationDelegateObserver alloc] init];
    [[NSNotificationCenter defaultCenter] addObserver:o selector:@selector(willFinishLaunching:)
                                                 name:NSApplicationWillFinishLaunchingNotification object:nil];
    [o observe];
    /* the observer lives as long as the process: its code must stay loaded */
    __recaulk_objc_added = 1;
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded, as the observer's methods are this image's */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_application_delegate();
    __recaulk_objc_pin_if_added();
}
