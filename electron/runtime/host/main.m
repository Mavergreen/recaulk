// Entry point: brings up NSApplication, and starts the bundled Node runtime as
// the main process EHApp serves.
#import <Cocoa/Cocoa.h>
#import <signal.h>
#import "EHApp.h"
#import "EHChildMainProcess.h"
#import "EHEngineChoice.h"
#import "EHEnvironment.h"
#import "EHTestAcceptor.h"
#import "EHWebKit1Preload.h"
#import "EHWebKitVersion.h"

static NSString *ReadTextFile(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        // First, before anything reads the environment. Here a developer may switch things on; the core gives nothing on.
        EHSetSwitches(EHTakeEnvironment());

        // Node closing its end of the socket first must not take the host down
        // with it; the write fails with EPIPE and shutdown carries on.
        signal(SIGPIPE, SIG_IGN);

        NSBundle *bundle = [NSBundle mainBundle];
        NSString *resourcePath = [bundle resourcePath];
        NSString *nodePath = [resourcePath stringByAppendingPathComponent:@"node"];
        NSString *bootstrapPath = [resourcePath stringByAppendingPathComponent:@"runtime/bootstrap.js"];
        NSString *appPath = [resourcePath stringByAppendingPathComponent:@"app"];

        for (NSString *required in @[nodePath, bootstrapPath, appPath]) {
            if (![[NSFileManager defaultManager] fileExistsAtPath:required]) {
                NSLog(@"[host] missing runtime component: %@", required);
                return 1;
            }
        }

        // NSApplication must exist before any AppKit object is created. Building a
        // view first leaves the process in a state where windows render without
        // their rounded corners, which is subtle and affects every window.
        NSApplication *application = [NSApplication sharedApplication];
        [application setActivationPolicy:NSApplicationActivationPolicyRegular];

        // The engine this app was converted against is the one it runs on. An
        // older WebKit than the converting machine had is told so and the app
        // stops here, before a window or the Node process exists.
        EHRequireWebKitVersion([bundle objectForInfoDictionaryKey:@"EHRequiredWebKitVersion"]);

        // The engine's own user agent names Safari, which is not what an app
        // built for Electron announces, and servers do read it: Bitwarden's
        // edge answers a Safari user agent from a shared cache and hands back
        // another account's KDF parameters, so the master key derives wrongly
        // and the password is rejected. The user agent Electron would have
        // presented is built instead. Chromium freezes the macOS version it
        // reports at 10_15_7, so this reports it the same way, and the Chrome
        // and Electron versions match the ones the shim reports in
        // process.versions.
        NSString *appName = [bundle objectForInfoDictionaryKey:@"CFBundleName"] ?: @"App";
        NSString *appVersion =
            [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"0.0.0";
        NSString *defaultUserAgent = [NSString stringWithFormat:
            @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
            @"(KHTML, like Gecko) %@/%@ Chrome/120.0.0.0 Electron/28.0.0 Safari/537.36",
            appName, appVersion];
        // Addons are linked with dynamic lookup, so a symbol this OS's
        // Objective-C runtime lacks is searched for across the images loaded in
        // the process when it is first called. Loading the shim into Node ahead
        // of any addon puts the modern runtime helpers where that search looks.
        NSMutableArray *inserted = [NSMutableArray array];
        NSString *objcShim = [resourcePath stringByAppendingPathComponent:@"libobjcShim.dylib"];
        if ([[NSFileManager defaultManager] fileExistsAtPath:objcShim])
            [inserted addObject:objcShim];
        // Conversion puts a stub here when an addon binds a symbol by flat
        // lookup: nothing declares a dependency on it, so there is no load
        // command to repoint and the definition has to already be in the
        // process by the time the addon is loaded.
        NSString *preloadPath = [resourcePath stringByAppendingPathComponent:@"preload"];
        for (NSString *entry in [[[NSFileManager defaultManager]
                contentsOfDirectoryAtPath:preloadPath error:NULL]
                sortedArrayUsingSelector:@selector(compare:)]) {
            if (![[entry pathExtension] isEqualToString:@"dylib"]) continue;
            [inserted addObject:[preloadPath stringByAppendingPathComponent:entry]];
        }

        // spec: electron/runtime/host/EHEngineChoice.h -- WebKit1, unless a developer asks for the other
        NSString *runtimePath = [resourcePath stringByAppendingPathComponent:@"runtime"];
        NSString *engineName = EHSwitch("RECAULK_ENGINE") ? @(EHSwitch("RECAULK_ENGINE")) : @"webkit1";
        NSError *error = nil;
        id<EHEngine> engine = EHMakeEngine(engineName, @{@"bundleId": [bundle bundleIdentifier] ?: @"", @"scripts": runtimePath,
            @"versions": @{@"electron": @"28.3.3", @"chrome": @"120.0.0.0", @"node": @"24.6.0"}, @"argv": @[[bundle executablePath] ?: @""],
            @"env": EHKeptEnvironment(), @"systemVersion": @"10.9.5"}, &error);
        if (!engine) {
            NSLog(@"[host] no engine: %@", [error localizedDescription]);
            return 1;
        }
        EHApp *delegate = [[EHApp alloc] initWithEngine:engine];
        [delegate setCreatesChildren:[engineName isEqual:@"wk"]];
        [delegate setResourcePath:resourcePath];
        [delegate setUserAgent:defaultUserAgent];      // and the shim gets the same below
        // There is no receipt here to compare with
        [delegate setAcceptor:[[[EHTestAcceptor alloc] init] autorelease]];
        if (!EHEngineAttributes(engineName)) {
            [delegate setRendererRuntimeSource:ReadTextFile([runtimePath stringByAppendingPathComponent:@"renderer.js"]) ?: @""];
            [delegate setPreloadForm:^(NSString *script) { return EHWebKit1PreloadText(script); }];
        }

        EHChildMainProcess *node = [[EHChildMainProcess alloc] initWithNodePath:nodePath insertLibraries:inserted];
        [node setDelegate:delegate];
        [delegate setMainProcess:node];
        if (![node startWithEntry:bootstrapPath values:@{
                @"appPath": appPath,
                @"resourcePath": resourcePath,
                @"bundlePath": [bundle bundlePath],
                @"userAgent": defaultUserAgent,
                @"appName": appName,
                @"appVersion": appVersion,
                @"attributed": EHEngineAttributes(engineName) ? @YES : @NO,
                @"debug": EHSwitch("EH_DEBUG") ? @YES : @NO,
                @"trace": EHSwitch("EH_TRACE") ? @YES : @NO} error:&error]) {
            NSLog(@"[host] %@", [error localizedDescription]);
            return 1;
        }
        [application setDelegate:delegate];

        [application run];
    }
    return 0;
}
