#import "EHEngineChoice.h"
#import "EHWKEngine.h"
#ifdef EH_TEST_HOST
#import "EHWebKit1Engine.h"
BOOL EHEngineAttributes(NSString *name) { return [name isEqual:@"wk"]; }
#endif

static NSError *failure(NSString *description) {
    return [NSError errorWithDomain:@"EHEngineChoice" code:1 userInfo:@{NSLocalizedDescriptionKey: description}];
}

id<EHEngine> EHMakeEngine(NSString *name, NSDictionary *told, NSError **error) {
#ifdef EH_TEST_HOST
    if ([name isEqual:@"webkit1"]) return [EHWebKit1Engine engine];
#endif
    if (![name isEqual:@"wk"]) {
        if (error) *error = failure([NSString stringWithFormat:@"there is no engine named %@", name]);
        return nil;
    }
    EHWKEngine *engine = [EHWKEngine engineWithBundleIdentifier:told[@"bundleId"] scripts:told[@"scripts"] error:error];
    EHWKSetup *setup = [engine setup];
    [setup setVersions:told[@"versions"]];
    [setup setArgv:told[@"argv"]];
    [setup setEnvironment:told[@"env"]];
    [setup setSystemVersion:told[@"systemVersion"]];
    [setup setObserve:told[@"observe"]];
    // Without its row no preload would run, and nothing would say so
    if (engine && ![setup surface]) {
        if (error) {
            NSDictionary *versions = [setup versions];
            *error = failure([NSString stringWithFormat:@"it doesn't know what Electron %@ gives a preload", versions[@"electron"]]);
        }
        return nil;
    }
    return engine;
}

BOOL EHHasWebKit(NSString *version, NSError **error) {
    NSString *why = nil;
    Class view = [WKWebView class];     // imported weakly
    if (!view) why = @"it has no WKWebView";
    else if (![view instancesRespondToSelector:@selector(_close)]) why = @"its WKWebView has no _close";
    else {
        NSBundle *loaded = [NSBundle bundleForClass:view];
        NSString *its = [loaded objectForInfoDictionaryKey:@"CFBundleVersion"];
        if (!version || ![its isEqual:version])
            why = [NSString stringWithFormat:@"version %@ was loaded, from %@, and not the %@ that is installed", its, [loaded bundlePath], version];
    }
    if (why && error) *error = failure(why);
    return !why;
}
