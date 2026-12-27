// platform: 10.9 x86_64
// spec: outside.h
#import <Carbon/Carbon.h>
#import <Cocoa/Cocoa.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <Security/Security.h>
#import <objc/runtime.h>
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
    if (!gKeychain) gKeychain = [[NSMutableDictionary alloc] init];
    gKeychain[itemOf(serviceLength, service, accountLength, account)] = [NSData dataWithBytes:data length:length];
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

// outside.py reads this table. A class's name starts with + if the message is to the class itself.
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
    {"NSStatusBar", {"statusItemWithLength:"}},
    {"NSDockTile", {"setBadgeLabel:"}},
    {"NSTextView", {"startSpeaking:"}},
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

static NSInteger nothing(id self, SEL command) {
    if (![self isKindOfClass:[NSUserDefaults class]])            // AppKit has values of its own to save
        note([NSString stringWithFormat:@"%@ %@", NSStringFromClass([self class]), NSStringFromSelector(command)]);
    BOOL asks = command == @selector(runModalForWindow:) || (command == @selector(runModal) && [self isKindOfClass:[NSAlert class]]);
    return asks ? NSAlertSecondButtonReturn : 0;
}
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
    if (selector == @selector(orderWindow:relativeTo:)) return (IMP)order;
    if (selector == @selector(pasteboardWithName:)) return (IMP)named;
    if (selector == @selector(generalPasteboard)) return (IMP)general;
    return (IMP)nothing;
}

// Also in each class below it that has its own, such as AppKit's private ones, but not in this program's
static BOOL standInAt(Class owner, SEL selector, Class *all, unsigned count, BOOL ofClass) {
    IMP fake = fakeOf(selector);
    Method real = class_getInstanceMethod(owner, selector);
    if (!real) return NO;
    const char *program = class_getImageName(objc_getClass("EHApp"));
    for (unsigned i = 0; i < count; i++) {
        Class each = ofClass ? object_getClass(all[i]) : all[i], above = each;
        while (above && above != owner) above = class_getSuperclass(above);
        const char *image = class_getImageName(all[i]);
        if (!above || (each != owner && image && program && strcmp(image, program) == 0)) continue;
        unsigned methods = 0;
        Method *its = class_copyMethodList(each, &methods);
        BOOL has = each == owner;
        for (unsigned m = 0; m < methods; m++) has = has || method_getName(its[m]) == selector;
        free(its);
        if (has) class_replaceMethod(each, selector, fake, method_getTypeEncoding(real));
    }
    return class_getMethodImplementation(owner, selector) == fake;
}

BOOL standInForOutside(NSMutableArray *calls) {
    gNoted = [calls retain];
    [[NSBundle bundleWithPath:@"/System/Library/Frameworks/SecurityInterface.framework"] load];
    gOrder = (void *)class_getMethodImplementation([NSWindow class], @selector(orderWindow:relativeTo:));
    gNamed = (void *)class_getMethodImplementation(object_getClass([NSPasteboard class]), @selector(pasteboardWithName:));
    unsigned count = 0;
    Class *all = objc_copyClassList(&count);
    BOOL whole = YES;
    for (size_t i = 0; i < sizeof kStandIns / sizeof *kStandIns; i++) {
        const char *name = kStandIns[i].owner;
        BOOL ofClass = *name == '+';
        Class owner = objc_getClass(name + ofClass);
        for (const char *const *selector = kStandIns[i].selectors; *selector; selector++) {
            if (owner && standInAt(ofClass ? object_getClass(owner) : owner, sel_registerName(*selector), all, count, ofClass)) continue;
            fprintf(stderr, "no stand-in for %s %s\n", name, *selector);
            whole = NO;
        }
    }
    free(all);
    return whole;
}
