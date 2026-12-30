#import "EHWKEngine.h"
#import "EHWKDataStore.h"
#import "EHWKPanels.h"
#import "EHWKPreferences.h"
#import "EHWKStore.h"
#import "EHWKView.h"

@implementation EHWKEngine {
    EHWKStore *_defaultStore;
    NSMutableDictionary *_sessions;   // a partition's name, as the app wrote it -> its store, until the app ends
    NSString *_bundleId;              // nil only on the engine whose stores are all in memory
    NSMutableDictionary *_identified; // store UUID -> first session using it
    NSMutableSet *_said;              // the names of the preferences whose loss the log has
}
@synthesize delegate = _delegate, setup = _setup, runsWithoutReceipt = _runsWithoutReceipt;

+ (EHWKEngine *)engineWithStore:(WKWebsiteDataStore *)native {
    if (!native) return nil;
    EHWKEngine *engine = [[[self alloc] init] autorelease];
    engine->_defaultStore = [[EHWKStore storeWithNative:native] retain];
    [engine->_defaultStore setEngine:engine];
    engine->_sessions = [[NSMutableDictionary alloc] init];
    engine->_identified = [[NSMutableDictionary alloc] init];
    engine->_said = [[NSMutableSet alloc] init];
    [[NSNotificationCenter defaultCenter] addObserver:engine selector:@selector(menuOpens:) name:NSMenuDidBeginTrackingNotification object:nil];
    return engine;
}

+ (EHWKEngine *)engineWithBundleIdentifier:(NSString *)bundleId scripts:(NSString *)directory error:(NSError **)error {
    NSUUID *identifier = EHStoreIdentifier(bundleId, @"");
    if (!identifier) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSKeyValueValidationError
            userInfo:@{NSLocalizedDescriptionKey: @"an app without a bundle identifier has no store"}];
        return nil;
    }
    EHWKEngine *engine = [self engineWithStore:[WKWebsiteDataStore dataStoreForIdentifier:identifier]];
    if (!engine) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadUnknownError
            userInfo:@{NSLocalizedDescriptionKey: @"the app's default website data store could not be opened"}];
        return nil;
    }
    engine->_bundleId = [bundleId copy];
    return [engine readScripts:directory error:error] ? engine : nil;
}

+ (EHWKEngine *)engineForTests { return [self engineWithStore:[WKWebsiteDataStore nonPersistentDataStore]]; }

- (BOOL)reportsParsing { return YES; }
- (NSArray *)stores { return [[_sessions allValues] arrayByAddingObject:_defaultStore]; }

- (void)dealloc {
    for (EHWKStore *store in [self stores]) { [store setEngine:nil]; }
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_identified release]; [_bundleId release];
    [_defaultStore release]; [_sessions release]; [_said release]; [_setup release];
    [super dealloc];
}

- (BOOL)readScripts:(NSString *)directory error:(NSError **)error {
    EHWKSetup *setup = [[EHWKSetup alloc] initWithDirectory:directory error:error];
    if (!setup) return NO;
    [_setup release];
    _setup = setup;
    return YES;
}

// Any page can have WebKit ask the user with a menu of one item, "Paste", by document.execCommand('paste') or navigator.clipboard's reads, and
// the page waits for the answer. In Electron the first does nothing without a permission, so here the menu is put away at once and the page is
// told no. platform: read in WebViewImpl::requestDOMPasteAccess, whose item goes to the menu's own delegate as no other menu's does.
// UNVERIFIED: that a menu can be put away as it opens, and what of it is seen, is for the guest
- (void)menuOpens:(NSNotification *)told {
    NSMenu *menu = [told object];
    NSMenuItem *item = [menu numberOfItems] == 1 ? [menu itemAtIndex:0] : nil;
    if (![item target] || [item target] != (id)[menu delegate] || ![[menu title] length] || ![[item title] isEqual:[menu title]]) return;
    [menu cancelTrackingWithoutAnimation];
    [menu performSelector:@selector(cancelTrackingWithoutAnimation) withObject:nil afterDelay:0 inModes:@[NSEventTrackingRunLoopMode, NSRunLoopCommonModes]];
}

// Whether the store is the one that the accepted preferences name; the app would otherwise share what it keeps apart
- (BOOL)isStore:(id)store named:(id)partition {
    NSString *name = [partition isKindOfClass:[NSString class]] ? partition : @"", *form = nil;
    if (EHPartitionForm(name, &form) == EHPartitionStored && ![form length]) return store == _defaultStore;
    return store == _sessions[name];
}

- (BOOL)takes:(NSDictionary *)preferences for:(NSInteger)viewId in:(id)store {
    NSString *why = EHWKRefusal(preferences, EHWKProgramSDK(), !_runsWithoutReceipt);
    if (!why && preferences[@"partition"] && ![self isStore:store named:preferences[@"partition"]])
        why = [NSString stringWithFormat:@"webPreferences.partition '%@' isn't the store that the view was given", preferences[@"partition"]];
    if (why) { NSLog(@"[host] view %ld: refused: %@", (long)viewId, why); return NO; }
    NSDictionary *lost = EHWKWithoutEffect(preferences);
    for (NSString *name in lost) {
        if (![_said containsObject:name]) { [_said addObject:name]; NSLog(@"[host] %@", lost[name]); }
    }
    return YES;
}

- (id<EHEngineView>)createViewWithConfiguration:(EHViewConfiguration *)configuration {
    id<EHEngineDataStore> store = [configuration dataStore] ?: _defaultStore;
    if (!_setup || ![(id)store isKindOfClass:[EHWKStore class]]) return nil;
    if (![self takes:[configuration webPreferences] for:[configuration viewId] in:store]) return nil;
    EHWKOpenRequest *request = (EHWKOpenRequest *)[configuration openRequest];
    if (request && ![self mayMake:configuration for:request in:store]) return nil;
    EHWKView *view = [[[EHWKView alloc] initWithConfiguration:configuration setup:_setup store:(EHWKStore *)store] autorelease];
    [request setMade:view];
    return view;
}

- (BOOL)mayMake:(EHViewConfiguration *)configuration for:(EHWKOpenRequest *)request in:(id<EHEngineDataStore>)store {
    NSString *why = nil;
    if (![request isKindOfClass:[EHWKOpenRequest class]] || ![request configuration] || [request made]) why = @"it is asked for once, and at once";
    else if ([request store] != store) why = @"its data store isn't its opener's";
    // platform: Aqua WebKit 9625.2.8.11.9.3 -- the child then stays in the document that it begins with, where no script of ours runs
    else if ([[configuration preloadScripts] count] && [[[request url] lowercaseString] hasPrefix:@"javascript:"])
        why = @"no preload would run at a javascript: address";
    if (why) NSLog(@"[host] view %ld: not made for window.open: %@", (long)[configuration viewId], why);
    return !why;
}

- (id<EHEngineDataStore>)dataStoreForPartition:(NSString *)partition {
    if (![partition length]) return _defaultStore;
    EHWKStore *store = _sessions[partition];
    if (store) return store;

    NSString *form = nil;
    if (EHPartitionForm(partition, &form) == EHPartitionStored) {
        if (![form length]) return _defaultStore;
        NSUUID *identifier = EHStoreIdentifier(_bundleId ?: @"dev.mavergreen.recaulk.test", form);
        if (!identifier) return nil;
        EHWKStore *first = _identified[identifier];
        if (first) store = [EHWKStore storeSharingDataWith:first];
        else {
            WKWebsiteDataStore *native = _bundleId ? [WKWebsiteDataStore dataStoreForIdentifier:identifier]
                                                  : [WKWebsiteDataStore nonPersistentDataStore];
            if (!native) return nil;
            store = [EHWKStore storeWithNative:native];
            _identified[identifier] = store;
        }
    } else {
        WKWebsiteDataStore *native = [WKWebsiteDataStore nonPersistentDataStore];
        if (!native) return nil;
        store = [EHWKStore storeWithNative:native];
    }
    [store setEngine:self];
    [store setName:partition];
    return _sessions[partition] = store;
}

- (void)completeSchemeRequest:(NSNumber *)requestId with:(NSDictionary *)response {
    for (EHWKStore *store in [self stores]) { [[store schemes] complete:requestId with:response]; }
}
@end
