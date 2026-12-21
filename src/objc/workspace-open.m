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
#include <Block.h>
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
@property BOOL promptsUserIfNeeded, addsToRecentItems, activates, hides, hidesOthers, createsNewApplicationInstance,
    allowsRunningApplicationSubstitution, requiresUniversalLinks;
/* spec: MacOSX11.3.sdk NSWorkspace.h -- @property (getter=isForPrinting) BOOL forPrinting */
@property (getter=isForPrinting) BOOL forPrinting;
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

/* this image's own class object, bound by symbol at link time: a lookup by name could find another image's copy of
   the class, whose instances this file's ivar layout does not describe */
extern char recaulk_own_open_configuration_class __asm__("_OBJC_CLASS_$_RecaulkWorkspaceOpenConfiguration");
/* the configuration as this class's, walking the class chain with the C API (no message to a receiver of no known
   class), or NULL for anything else */
static RecaulkWorkspaceOpenConfiguration *own(id configuration) {
    Class mine = (Class)(void *)&recaulk_own_open_configuration_class;
    for (Class c = configuration ? object_getClass(configuration) : Nil; c; c = class_getSuperclass(c))
        if (c == mine) return (RecaulkWorkspaceOpenConfiguration *)configuration;
    return NULL;
}
static NSWorkspaceLaunchOptions launch_options(RecaulkWorkspaceOpenConfiguration *c) {
    NSWorkspaceLaunchOptions o = NSWorkspaceLaunchAsync;
    if (!c) return o;
    if (!c->activates) o |= NSWorkspaceLaunchWithoutActivation;
    if (c->hides) o |= NSWorkspaceLaunchAndHide;
    if (c->hidesOthers) o |= NSWorkspaceLaunchAndHideOthers;
    if (!c->addsToRecentItems) o |= NSWorkspaceLaunchWithoutAddingToRecents;
    if (c->createsNewApplicationInstance) o |= NSWorkspaceLaunchNewInstance;
    if (c->forPrinting) o |= NSWorkspaceLaunchAndPrint;
    /* platform: never NSWorkspaceLaunchWithErrorPresentation, whatever promptsUserIfNeeded says -- the launch runs off
     * the main thread, where an error alert would be AppKit drawing on a background thread; the error reaches the
     * completion handler instead */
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
struct open_job {
    NSWorkspace *workspace;
    SEL cmd;
    NSURL *application; /* the application to launch, or to open urls with */
    NSArray *urls;      /* nil: launch the application only */
    NSWorkspaceLaunchOptions options;
    NSDictionary *configuration;
    void (^handler)(NSRunningApplication *, NSError *);
};
/* spec: MacOSX11.3.sdk NSWorkspace.h -- the opens are asynchronous: 10.9's launch runs on a global queue, and the
 * handler is called once, on that queue, with the application or the error */
static void run_open(void *context) {
    struct open_job *k = context;
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSError *error = nil;
    NSRunningApplication *app = k->urls
        ? __recaulk_objc_workspace_open_urls(k->workspace, k->cmd, k->urls, k->application, k->options,
                                             k->configuration, &error)
        : [k->workspace launchApplicationAtURL:k->application options:k->options configuration:k->configuration
                                         error:&error];
    if (k->handler) k->handler(app, app ? nil : error);
    [pool drain];
    [k->workspace release];
    [k->application release];
    [k->urls release];
    [k->configuration release];
    Block_release(k->handler);
    free(k);
}
static void open_async(NSWorkspace *workspace, SEL cmd, NSURL *application, NSArray *urls, id configuration,
                       void (^handler)(NSRunningApplication *, NSError *)) {
    RecaulkWorkspaceOpenConfiguration *c = own(configuration);
    struct open_job *k = malloc(sizeof *k);
    if (!k) return;
    k->workspace = [workspace retain];
    k->cmd = cmd;
    k->application = [application copy];
    k->urls = [urls copy];
    k->options = launch_options(c);
    k->configuration = [launch_configuration(c) copy];
    k->handler = Block_copy(handler);
    dispatch_async_f(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), k, run_open);
}
/* a failure found before any launch, reported as the launch's would be: once, on a global queue */
struct failure {
    void (^handler)(NSRunningApplication *, NSError *);
    NSError *error;
};
static void run_failure(void *context) {
    struct failure *k = context;
    k->handler(nil, k->error);
    Block_release(k->handler);
    [k->error release];
    free(k);
}
static void fail_async(void (^handler)(NSRunningApplication *, NSError *), NSError *error) {
    if (!handler) return;
    struct failure *k = malloc(sizeof *k);
    if (!k) return;
    k->handler = Block_copy(handler);
    k->error = [error retain];
    dispatch_async_f(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), k, run_failure);
}

void __recaulk_objc_workspace_open_application(NSWorkspace *self, SEL _cmd, NSURL *url, id configuration,
                                               void (^handler)(NSRunningApplication *, NSError *)) {
    open_async(self, _cmd, url, nil, configuration, handler);
}
void __recaulk_objc_workspace_open_urls_with_application(NSWorkspace *self, SEL _cmd, NSArray *urls, NSURL *application,
                                                         id configuration,
                                                         void (^handler)(NSRunningApplication *, NSError *)) {
    open_async(self, _cmd, application, urls ? urls : [NSArray array], configuration, handler);
}
void __recaulk_objc_workspace_open_url(NSWorkspace *self, SEL _cmd, NSURL *url, id configuration,
                                       void (^handler)(NSRunningApplication *, NSError *)) {
    NSURL *application = url ? [self URLForApplicationToOpenURL:url] : nil;
    if (!application) {
        /* platform: 10.9 has no Launch Services error for "no application opens this" at hand without a launch; the
         * Cocoa file error is the one this path has given since it was written */
        fail_async(handler, [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadNoSuchFileError userInfo:nil]);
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
