// platform: 10.9 x86_64
// spec: outside.h
#import <Carbon/Carbon.h>
#import <Cocoa/Cocoa.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#import <pwd.h>
#import "outside.h"

static NSMutableArray *gNoted;
static void note(NSString *what) {
    what = [@"outside " stringByAppendingString:what];
    if (gNoted) @synchronized (gNoted) { [gNoted addObject:what]; }
    else NSLog(@"%@", what);
}

#pragma mark - Functions: the program's own come before a library's

void NSBeep(void) { note(@"NSBeep"); }

static NSMutableDictionary *gKeychain;      // "SERVICE ACCOUNT" -> NSData
static NSString *itemOf(UInt32 serviceLength, const char *service, UInt32 accountLength, const char *account) {
    return [NSString stringWithFormat:@"%.*s %.*s", (int)serviceLength, service, (int)accountLength, account];
}
OSStatus SecKeychainFindGenericPassword(CFTypeRef keychains, UInt32 serviceLength, const char *service, UInt32 accountLength, const char *account,
                                        UInt32 *length, void **data, SecKeychainItemRef *item) {
    note(@"SecKeychainFindGenericPassword");
    NSData *kept = gKeychain[itemOf(serviceLength, service, accountLength, account)];
    if (!kept) return errSecItemNotFound;
    if (length) *length = (UInt32)[kept length];
    if (data) memcpy(*data = malloc([kept length] + 1), [kept bytes], [kept length]);
    if (item) *item = NULL;
    return errSecSuccess;
}
OSStatus SecKeychainAddGenericPassword(SecKeychainRef keychain, UInt32 serviceLength, const char *service, UInt32 accountLength, const char *account,
                                       UInt32 length, const void *data, SecKeychainItemRef *item) {
    note(@"SecKeychainAddGenericPassword");
    NSString *name = itemOf(serviceLength, service, accountLength, account);
    if (!gKeychain) gKeychain = [[NSMutableDictionary alloc] init];
    if (gKeychain[name]) return errSecDuplicateItem;
    gKeychain[name] = [NSData dataWithBytes:data length:length];
    if (item) *item = NULL;
    return errSecSuccess;
}
OSStatus SecKeychainItemFreeContent(SecKeychainAttributeList *attributes, void *data) { free(data); return errSecSuccess; }

OSStatus LSSetDefaultHandlerForURLScheme(CFStringRef scheme, CFStringRef handler) { note(@"LSSetDefaultHandlerForURLScheme"); return noErr; }
LSSharedFileListItemRef LSSharedFileListInsertItemURL(LSSharedFileListRef list, LSSharedFileListItemRef after, CFStringRef name, IconRef icon,
                                                      CFURLRef url, CFDictionaryRef set, CFArrayRef clear) {
    note(@"LSSharedFileListInsertItemURL");
    return NULL;
}
OSStatus LSSharedFileListItemRemove(LSSharedFileListRef list, LSSharedFileListItemRef item) { note(@"LSSharedFileListItemRemove"); return noErr; }

OSStatus RegisterEventHotKey(UInt32 key, UInt32 modifiers, EventHotKeyID identifier, EventTargetRef target, OptionBits options, EventHotKeyRef *ref) {
    static char aKey;
    note(@"RegisterEventHotKey");
    *ref = (EventHotKeyRef)&aKey;
    return noErr;
}
OSStatus UnregisterEventHotKey(EventHotKeyRef ref) { note(@"UnregisterEventHotKey"); return noErr; }

IOReturn IOPMAssertionCreateWithName(CFStringRef type, IOPMAssertionLevel level, CFStringRef name, IOPMAssertionID *assertion) {
    note(@"IOPMAssertionCreateWithName");
    *assertion = 1;
    return kIOReturnSuccess;
}
IOReturn IOPMAssertionRelease(IOPMAssertionID assertion) { note(@"IOPMAssertionRelease"); return kIOReturnSuccess; }

#pragma mark - Messages

// outside.py reads this table. A class's name starts with + if the message is to the class itself; * is each class that has its own,
// for what goes to whichever view a person is in.
static const struct { const char *owner, *selectors[16]; } kStandIns[] = {
    {"NSAlert", {"runModal", "beginSheetModalForWindow:modalDelegate:didEndSelector:contextInfo:", "beginSheetModalForWindow:completionHandler:"}},
    {"NSSavePanel", {"runModal", "beginSheetModalForWindow:completionHandler:", "beginWithCompletionHandler:"}},
    {"NSOpenPanel", {"runModal", "beginSheetModalForWindow:completionHandler:", "beginWithCompletionHandler:"}},
    {"SFCertificateTrustPanel", {"runModalForTrust:message:", "beginSheetForWindow:modalDelegate:didEndSelector:contextInfo:trust:message:"}},
    {"NSApplication", {"runModalForWindow:", "beginSheet:modalForWindow:modalDelegate:didEndSelector:contextInfo:", "requestUserAttention:",
        "cancelUserAttentionRequest:", "orderFrontStandardAboutPanel:", "orderFrontStandardAboutPanelWithOptions:", "setActivationPolicy:",
        "activateIgnoringOtherApps:", "hide:", "hideOtherApplications:", "unhide:", "unhideAllApplications:", "arrangeInFront:",
        "setApplicationIconImage:"}},
    {"NSWindow", {"makeKeyAndOrderFront:", "orderFrontRegardless", "orderFront:", "orderBack:", "orderWindow:relativeTo:",
        "beginSheet:completionHandler:", "beginCriticalSheet:completionHandler:", "toggleFullScreen:", "miniaturize:", "performMiniaturize:",
        "deminiaturize:"}},
    {"NSPrintOperation", {"runOperation", "runOperationModalForWindow:delegate:didRunSelector:contextInfo:"}},
    {"NSMenu", {"popUpMenuPositioningItem:atLocation:inView:"}},
    {"NSSharingServicePicker", {"showRelativeToRect:ofView:preferredEdge:"}},
    {"NSSharingService", {"performWithItems:"}},
    {"NSStatusBar", {"statusItemWithLength:", "removeStatusItem:"}},
    {"NSDockTile", {"setBadgeLabel:"}},
    {"*", {"startSpeaking:"}},
    {"NSWorkspace", {"openURL:", "openFile:", "selectFile:inFileViewerRootedAtPath:", "activateFileViewerSelectingURLs:", "launchApplication:",
        "performFileOperation:source:destination:files:tag:"}},
    {"NSDocumentController", {"noteNewRecentDocumentURL:", "clearRecentDocuments:"}},
    {"NSDistributedNotificationCenter", {"postNotificationName:object:", "postNotificationName:object:userInfo:",
        "postNotificationName:object:userInfo:deliverImmediately:", "postNotificationName:object:userInfo:options:"}},
    {"NSUserDefaults", {"setObject:forKey:", "removeObjectForKey:"}},
    {"NSHTTPCookieStorage", {"setCookie:", "deleteCookie:"}},
    {"NSURLCredentialStorage", {"allCredentials", "removeCredential:forProtectionSpace:"}},
    {"+NSUserNotificationCenter", {"defaultUserNotificationCenter"}},
    {"+NSTask", {"launchedTaskWithLaunchPath:arguments:"}},
    {"+NSPasteboard", {"generalPasteboard", "pasteboardWithName:"}},
};

static NSInteger gSheet;     // what ends the session of the sheet that was begun last
static NSInteger nothing(id self, SEL command) {
    note([NSString stringWithFormat:@"%@ %@", NSStringFromClass([self class]), NSStringFromSelector(command)]);
    NSInteger answer = 0;        // a panel's Cancel
    if ([self isKindOfClass:[NSAlert class]]) answer = [[self buttons] count] > 1 ? NSAlertSecondButtonReturn : NSAlertFirstButtonReturn;
    if (command == @selector(runModal)) return answer;
    if (command == @selector(runModalForWindow:)) { answer = gSheet; gSheet = 0; return answer; }
    if ([NSStringFromSelector(command) hasPrefix:@"beginSheet"]) gSheet = answer;
    return 0;
}
// spec: NSUserDefaults -- a program's arguments come before its settings, and are never saved
static void setDefault(id self, SEL command, id value, NSString *key) {
    note([NSString stringWithFormat:@"NSUserDefaults %@ %@", NSStringFromSelector(command), key]);
    @synchronized ([NSUserDefaults class]) {
        NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:[self volatileDomainForName:NSArgumentDomain]];
        if (value) all[key] = value; else [all removeObjectForKey:key];
        [self removeVolatileDomainForName:NSArgumentDomain];
        [self setVolatileDomain:all forName:NSArgumentDomain];
    }
}
static void removeDefault(id self, SEL command, NSString *key) { setDefault(self, command, nil, key); }

// What the host asks of a status item, and no more: anything else raises
@interface OutsideStatusItem : NSObject
@property (retain) NSString *title, *toolTip;
@property (retain) NSImage *image;
@property (retain) NSMenu *menu;
@property (assign) id target;
@property (assign) SEL action;
@property (assign) BOOL highlightMode;
@end
@implementation OutsideStatusItem
@synthesize title = _title, toolTip = _toolTip, image = _image, menu = _menu, target = _target, action = _action, highlightMode = _highlightMode;
- (void)dealloc { [_title release]; [_toolTip release]; [_image release]; [_menu release]; [super dealloc]; }
@end
static id statusItem(id self, SEL command, CGFloat length) { nothing(self, command); return [[[OutsideStatusItem alloc] init] autorelease]; }

// platform: AppKit draws dataWithPDFInsideRect: as a print operation of its own, which copies into memory and shows nothing
static BOOL (*gRun)(id, SEL);
static BOOL run(id self, SEL command) { return [self isCopyingOperation] ? gRun(self, command) : (nothing(self, command), NO); }
static void (*gOrder)(id, SEL, NSWindowOrderingMode, NSInteger);
static void order(id self, SEL command, NSWindowOrderingMode place, NSInteger other) {
    if (place == NSWindowOut) gOrder(self, command, place, other); else nothing(self, command);
}
// The ones that all programs share, by a name of this program's
static NSPasteboard *(*gNamed)(id, SEL, NSString *);
static NSPasteboard *named(id self, SEL command, NSString *name) {
    if ([@[NSGeneralPboard, NSFindPboard, NSFontPboard, NSRulerPboard, NSDragPboard] containsObject:name])
        name = [NSString stringWithFormat:@"dev.mavergreen.recaulk.test.%d %@", getpid(), name];
    return gNamed(self, @selector(pasteboardWithName:), name);
}
static NSPasteboard *general(id self, SEL command) { return named(self, command, NSGeneralPboard); }

static IMP fakeOf(SEL selector) {
    if (selector == @selector(runOperation)) return (IMP)run;
    if (selector == @selector(orderWindow:relativeTo:)) return (IMP)order;
    if (selector == @selector(setObject:forKey:)) return (IMP)setDefault;
    if (selector == @selector(removeObjectForKey:)) return (IMP)removeDefault;
    if (selector == @selector(statusItemWithLength:)) return (IMP)statusItem;
    if (selector == @selector(pasteboardWithName:)) return (IMP)named;
    if (selector == @selector(generalPasteboard)) return (IMP)general;
    return (IMP)nothing;
}

// The shared jar and its write methods are stood in for independently. Returning the real
// jar in the guest would still discard both writes without this exception.
static __thread NSHTTPCookieStorage *guestJar;

static void withCookieJar(NSHTTPCookieStorage *jar, void (*use)(void)) {
    guestJar = jar;
    @try { use(); }
    @finally { guestJar = nil; }
}

BOOL withGuestCookieWrites(void (*use)(void)) {
    const char *asked = getenv("RECAULK_ELECTRON_PROBES");
    if (guestJar || !asked || strcmp(asked, "true") || !hasScratchHome()
        || access("/usr/local/sbin/guest-macosx-shutdown", X_OK) != 0) return NO;
    NSHTTPCookieStorage *jar = [NSHTTPCookieStorage sharedHTTPCookieStorage];
    if (![jar isKindOfClass:[NSHTTPCookieStorage class]]) return NO;
    withCookieJar(jar, use);
    return YES;
}

static IMP cookieGuard(SEL selector, IMP original) {
    return imp_implementationWithBlock(^(id jar, NSHTTPCookie *cookie) {
        if (jar == guestJar && [[cookie domain] isEqualToString:@"unit.invalid"])
            ((void (*)(id, SEL, NSHTTPCookie *))original)(jar, selector, cookie);
        else nothing(jar, selector);
    });
}

// Also in each class below it that has its own, such as AppKit's private ones, but not in this program's. owner Nil: in any class.
static BOOL standInAt(Class owner, SEL selector, Class *all, unsigned count, BOOL ofClass) {
    IMP fake = fakeOf(selector), wanted = fake;
    if (owner && !class_getInstanceMethod(owner, selector)) return NO;
    BOOL any = NO;
    const char *program = class_getImageName(objc_getClass("EHApp"));
    for (unsigned i = 0; i < count; i++) {
        Class each = ofClass ? object_getClass(all[i]) : all[i], above = each;
        while (above && above != owner) above = class_getSuperclass(above);
        const char *image = class_getImageName(all[i]);
        if (above != owner || (each != owner && image && program && strcmp(image, program) == 0)) continue;
        unsigned methods = 0;
        Method *its = class_copyMethodList(each, &methods);
        BOOL has = each == owner;
        for (unsigned m = 0; m < methods; m++) has = has || method_getName(its[m]) == selector;
        free(its);
        if (!has) continue;
        Method method = class_getInstanceMethod(each, selector);
        IMP replacement = fake;
        if (selector == @selector(setCookie:) || selector == @selector(deleteCookie:))
            replacement = cookieGuard(selector, method_getImplementation(method));
        if (!replacement) return NO;
        if (each == owner) wanted = replacement;
        class_replaceMethod(each, selector, replacement, method_getTypeEncoding(method));
        if (class_getMethodImplementation(each, selector) != replacement) return NO;
        any = YES;
    }
    return any && (!owner || class_getMethodImplementation(owner, selector) == wanted);
}

// platform: CFFIXED_USER_HOME moves NSHomeDirectory() on 10.9, and HOME alone doesn't
BOOL hasScratchHome(void) {
    struct passwd *user = getpwuid(getuid());
    char its[PATH_MAX], theirs[PATH_MAX];
    return user && realpath(user->pw_dir, theirs) && realpath([NSHomeDirectory() fileSystemRepresentation], its) && strcmp(its, theirs) != 0;
}

BOOL standInForOutside(NSMutableArray *calls) {
    if (!hasScratchHome()) {
        fprintf(stderr, "no stand-in for the user's own home directory: set CFFIXED_USER_HOME\n");
        return NO;
    }
    gNoted = [calls retain];
    [[NSBundle bundleWithPath:@"/System/Library/Frameworks/SecurityInterface.framework"] load];
    gOrder = (void *)class_getMethodImplementation([NSWindow class], @selector(orderWindow:relativeTo:));
    Class prints = object_getClass([NSPrintOperation printOperationWithView:[[[NSView alloc] init] autorelease]]);
    gRun = (void *)class_getMethodImplementation(prints, @selector(runOperation));
    gNamed = (void *)class_getMethodImplementation(object_getClass([NSPasteboard class]), @selector(pasteboardWithName:));
    unsigned count = 0;
    Class *all = objc_copyClassList(&count);
    BOOL whole = YES;
    for (size_t i = 0; i < sizeof kStandIns / sizeof *kStandIns; i++) {
        const char *name = kStandIns[i].owner;
        BOOL ofClass = *name == '+', any = *name == '*';
        Class owner = any ? Nil : objc_getClass(name + ofClass);
        for (const char *const *selector = kStandIns[i].selectors; *selector; selector++) {
            if ((owner || any) && standInAt(ofClass ? object_getClass(owner) : owner, sel_registerName(*selector), all, count, ofClass)) continue;
            fprintf(stderr, "no stand-in for %s %s\n", name, *selector);
            whole = NO;
        }
    }
    free(all);
    return whole;
}
