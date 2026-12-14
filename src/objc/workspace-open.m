/* NSWorkspace's configuration-based opens (10.15, MacOSX11.3.sdk NSWorkspace.h) as one schema-2 group behind its own
 * root, ___recaulk_objc_activate_workspace_open, with RecaulkWorkspaceOpenConfiguration, a stand-in for 10.15's
 * NSWorkspaceOpenConfiguration, which 10.9 lacks (libRecaulkObjC.dylib exports it under that name too,
 * build/objc-dylib-aliases.txt):
 *   -openApplicationAtURL:configuration:completionHandler: over 10.6's -launchApplicationAtURL:options:configuration:error:
 *   -openURL:configuration:completionHandler: and -openURLs:withApplicationAtURL:configuration:completionHandler: over
 *     10.10's -openURLs:withApplicationAtURL:options:configuration:error: as Recaulk provides it (workspace.m), the
 *     default application for a URL from 10.6's -URLForApplicationToOpenURL:
 * The configuration's properties become 10.9's launch options and configuration dictionary: activates (NO:
 * NSWorkspaceLaunchWithoutActivation), hides (AndHide), hidesOthers (AndHideOthers), addsToRecentItems (NO:
 * WithoutAddingToRecents), createsNewApplicationInstance (NewInstance), forPrinting (AndPrint), promptsUserIfNeeded
 * (WithErrorPresentation, 10.9's one way to put a failure to the user), arguments, environment, appleEvent and
 * architecture (NSWorkspaceLaunchConfigurationArguments, Environment, AppleEvent, Architecture). 10.9 has nothing for
 * allowsRunningApplicationSubstitution or requiresUniversalLinks, which are kept and read back only. A configuration
 * that is not this class's (nil included) opens with 10.15's defaults. Every open is asynchronous
 * (NSWorkspaceLaunchAsync), and the completion handler is called once, on a global queue, as 10.15 calls it on a
 * concurrent queue, with the running application or nil and the error. The root registers with the runtime's C API
 * only, in the one shape Drydock's verifier follows (README.md "Objective-C methods"): literal names, every member
 * looked up before any is added. */
#import "workspace-private.h"
#import <objc/runtime.h>
#include <mach/machine.h>
#include <stdlib.h>
#include "providers-generated.h"
#include "pin-self.h"

/* platform: copyWithZone: without a declared <NSCopying> -- adopting the protocol emits its metadata under
 * compiler-named symbols whose linkage differs between 10.9's clang and the release compiler; -copy works either way */
@interface RecaulkWorkspaceOpenConfiguration : NSObject {
@public
    BOOL promptsUserIfNeeded, addsToRecentItems, activates, hides, hidesOthers, forPrinting,
        createsNewApplicationInstance, allowsRunningApplicationSubstitution, requiresUniversalLinks;
    NSArray *arguments;
    NSDictionary *environment;
    NSAppleEventDescriptor *appleEvent;
    cpu_type_t architecture;
}
+ (instancetype)configuration;
@property BOOL promptsUserIfNeeded, addsToRecentItems, activates, hides, hidesOthers, forPrinting,
    createsNewApplicationInstance, allowsRunningApplicationSubstitution, requiresUniversalLinks;
@property (copy) NSArray *arguments;
@property (copy) NSDictionary *environment;
@property (retain) NSAppleEventDescriptor *appleEvent;
@property cpu_type_t architecture;
@end

@implementation RecaulkWorkspaceOpenConfiguration
@synthesize promptsUserIfNeeded, addsToRecentItems, activates, hides, hidesOthers, forPrinting,
    createsNewApplicationInstance, allowsRunningApplicationSubstitution, requiresUniversalLinks, arguments, environment,
    appleEvent, architecture;
+ (instancetype)configuration {
    RecaulkWorkspaceOpenConfiguration *c = [RecaulkWorkspaceOpenConfiguration alloc];
    return [[c init] autorelease];
}
/* spec: MacOSX11.3.sdk NSWorkspace.h -- each property's documented default */
- (instancetype)init {
    if ((self = [super init])) {
        promptsUserIfNeeded = YES;
        addsToRecentItems = YES;
        activates = YES;
        allowsRunningApplicationSubstitution = YES;
        arguments = [[NSArray alloc] init];
        environment = [[NSDictionary alloc] init];
        architecture = CPU_TYPE_ANY;
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone {
    RecaulkWorkspaceOpenConfiguration *c = [RecaulkWorkspaceOpenConfiguration allocWithZone:zone];
    c = [c init];
    c->promptsUserIfNeeded = promptsUserIfNeeded;
    c->addsToRecentItems = addsToRecentItems;
    c->activates = activates;
    c->hides = hides;
    c->hidesOthers = hidesOthers;
    c->forPrinting = forPrinting;
    c->createsNewApplicationInstance = createsNewApplicationInstance;
    c->allowsRunningApplicationSubstitution = allowsRunningApplicationSubstitution;
    c->requiresUniversalLinks = requiresUniversalLinks;
    c.arguments = arguments;
    c.environment = environment;
    c.appleEvent = appleEvent;
    c->architecture = architecture;
    return c;
}
- (void)dealloc {
    [arguments release];
    [environment release];
    [appleEvent release];
    [super dealloc];
}
@end

/* the configuration as this class's, walking the class chain with the C API (no message to a receiver of no known
   class), or NULL for anything else */
static RecaulkWorkspaceOpenConfiguration *own(id configuration) {
    Class mine = objc_getClass("RecaulkWorkspaceOpenConfiguration");
    for (Class c = configuration ? object_getClass(configuration) : Nil; c; c = class_getSuperclass(c))
        if (c == mine) return (RecaulkWorkspaceOpenConfiguration *)configuration;
    return NULL;
}
static NSWorkspaceLaunchOptions launch_options(RecaulkWorkspaceOpenConfiguration *c) {
    NSWorkspaceLaunchOptions o = NSWorkspaceLaunchAsync;
    if (!c) return o | NSWorkspaceLaunchWithErrorPresentation;
    if (!c->activates) o |= NSWorkspaceLaunchWithoutActivation;
    if (c->hides) o |= NSWorkspaceLaunchAndHide;
    if (c->hidesOthers) o |= NSWorkspaceLaunchAndHideOthers;
    if (!c->addsToRecentItems) o |= NSWorkspaceLaunchWithoutAddingToRecents;
    if (c->createsNewApplicationInstance) o |= NSWorkspaceLaunchNewInstance;
    if (c->forPrinting) o |= NSWorkspaceLaunchAndPrint;
    if (c->promptsUserIfNeeded) o |= NSWorkspaceLaunchWithErrorPresentation;
    return o;
}
static NSDictionary *launch_configuration(RecaulkWorkspaceOpenConfiguration *c) {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    if (!c) return d;
    if (c->arguments) [d setObject:c->arguments forKey:NSWorkspaceLaunchConfigurationArguments];
    if (c->environment) [d setObject:c->environment forKey:NSWorkspaceLaunchConfigurationEnvironment];
    if (c->appleEvent) [d setObject:c->appleEvent forKey:NSWorkspaceLaunchConfigurationAppleEvent];
    if (c->architecture != CPU_TYPE_ANY)
        [d setObject:[NSNumber numberWithInt:c->architecture] forKey:NSWorkspaceLaunchConfigurationArchitecture];
    return d;
}
/* platform: a plain function and context, not a capturing block -- a block's descriptor is a compiler-named symbol whose
 * linkage differs between 10.9's clang and the release compiler (tests/plain-build-parity.sh) */
struct completion {
    void (^handler)(NSRunningApplication *, NSError *);
    NSRunningApplication *app;
    NSError *error;
};
static void run_completion(void *context) {
    struct completion *k = context;
    k->handler(k->app, k->error);
    [k->handler release];
    [k->app release];
    [k->error release];
    free(k);
}
static void complete(void (^handler)(NSRunningApplication *, NSError *), NSRunningApplication *app, NSError *error) {
    if (!handler) return;
    struct completion *k = malloc(sizeof *k);
    if (!k) return;
    k->handler = [handler copy];
    k->app = [app retain];
    k->error = [error retain];
    dispatch_async_f(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), k, run_completion);
}

void __recaulk_objc_workspace_open_application(NSWorkspace *self, SEL _cmd, NSURL *url, id configuration,
                                               void (^handler)(NSRunningApplication *, NSError *)) {
    (void)_cmd;
    RecaulkWorkspaceOpenConfiguration *c = own(configuration);
    NSError *error = nil;
    NSRunningApplication *app = [self launchApplicationAtURL:url options:launch_options(c)
                                               configuration:launch_configuration(c) error:&error];
    complete(handler, app, app ? nil : error);
}
void __recaulk_objc_workspace_open_urls_with_application(NSWorkspace *self, SEL _cmd, NSArray *urls, NSURL *application,
                                                         id configuration,
                                                         void (^handler)(NSRunningApplication *, NSError *)) {
    RecaulkWorkspaceOpenConfiguration *c = own(configuration);
    NSError *error = nil;
    NSRunningApplication *app = __recaulk_objc_workspace_open_urls(self, _cmd, urls, application, launch_options(c),
                                                                    launch_configuration(c), &error);
    complete(handler, app, app ? nil : error);
}
void __recaulk_objc_workspace_open_url(NSWorkspace *self, SEL _cmd, NSURL *url, id configuration,
                                       void (^handler)(NSRunningApplication *, NSError *)) {
    NSURL *application = url ? [self URLForApplicationToOpenURL:url] : nil;
    if (!application) {
        complete(handler, nil, [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadNoSuchFileError userInfo:nil]);
        return;
    }
    __recaulk_objc_workspace_open_urls_with_application(self, _cmd, [NSArray arrayWithObject:url], application,
                                                        configuration, handler);
}

__attribute__((noinline)) void __recaulk_objc_activate_workspace_open(void) {
    Class cls = objc_getClass(RECAULK_WORKSPACE_OPEN_APPLICATION_CLASS);
    if (!cls) return;
    SEL application = sel_registerName(RECAULK_WORKSPACE_OPEN_APPLICATION_SELECTOR);
    SEL urls = sel_registerName(RECAULK_WORKSPACE_OPEN_URLS_WITH_APPLICATION_SELECTOR);
    SEL url = sel_registerName(RECAULK_WORKSPACE_OPEN_URL_SELECTOR);
    if (class_getInstanceMethod(cls, application) || class_getInstanceMethod(cls, urls)
        || class_getInstanceMethod(cls, url)) return;
    if (class_addMethod(cls, application, (IMP)__recaulk_objc_workspace_open_application,
                        RECAULK_WORKSPACE_OPEN_APPLICATION_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(cls, urls, (IMP)__recaulk_objc_workspace_open_urls_with_application,
                        RECAULK_WORKSPACE_OPEN_URLS_WITH_APPLICATION_ENCODING))
        __recaulk_objc_added = 1;
    if (class_addMethod(cls, url, (IMP)__recaulk_objc_workspace_open_url, RECAULK_WORKSPACE_OPEN_URL_ENCODING))
        __recaulk_objc_added = 1;
    /* Not a tail call: Drydock 0.7.0's executor loses the failed-add path of a class_addMethod reached by a jump
       (regexec.c do_call: the fork keeps the jump's fall-through address), so the last add returns here. */
    __asm__ volatile("" ::: "memory");
}
/* spec: pin-self.h -- the image stays loaded if a root in it added methods, so their IMPs never dangle */
__attribute__((constructor)) static void activateAtLoad(void) {
    __recaulk_objc_activate_workspace_open();
    __recaulk_objc_pin_if_added();
}
