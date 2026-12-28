// The core's entry, which the loader calls with an app whose receipt it has accepted. Until `launched` has given the app's state
// there is no acceptor, and without one EHApp refuses everything. There is no way to run without a receipt here.
// spec: electron/runtime/loader/loader.h EHStart launched -- the checks that come before it, in its order
#import <Cocoa/Cocoa.h>
#include <dlfcn.h>
#include <node_version.h>
#include <signal.h>
#import "EHAcceptance.h"
#import "EHApp.h"
#import "EHChildMainProcess.h"
#import "EHEngineChoice.h"
#import "EHEnvironment.h"
#include "EHAddon.h"
#include "EHNodeFacts.h"
#include "EHRefusal.h"
#include "loader.h"

enum { WhySize = 2000 };

// REQUIREMENT: the observation's word, or NULL if it isn't about one
static int refuse(const EHStart *start, const char *requirement, const char *subject, const char *why) {
    if (requirement) EHObserveEvent(&start->run, &(EHEvent){.kind = "requirement-refused", .requirement = requirement});
    return EHRefuse(subject, why, 1);
}
static const char *reasonOf(NSError *error) { return [[error localizedDescription] UTF8String] ?: "it gives no reason"; }

static NSString *text(id x) {
    NSString *trimmed = [x isKindOfClass:[NSString class]] ? [x stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : nil;
    return [trimmed length] ? trimmed : nil;
}

// The app's name and version as Electron has them (read, shell/common/application_info.cc and lib/browser/init.ts at 28.3.3)
static NSDictionary *packageOf(NSString *payload, const EHReceipt *receipt) {
    NSData *data = [NSData dataWithContentsOfFile:[payload stringByAppendingPathComponent:@"package.json"]];
    id decoded = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    NSDictionary *package = [decoded isKindOfClass:[NSDictionary class]] ? decoded : @{};
    const char *bundles = EHJSONString(EHJSONMember(EHJSONMember(EHJSONMember(EHReceiptRoot(receipt), "input"), "bundle"), "version"));
    return @{@"name": text(package[@"productName"]) ?: text(package[@"name"]) ?: @"Electron", @"version": text(package[@"version"]) ?: (bundles ? @(bundles) : nil) ?: @"0.0.0"};
}

static NSString *userAgent(NSDictionary *package, NSString *electron, NSString *chrome) {
    NSString *product = package[@"name"];
    NSString *name = [product stringByReplacingOccurrencesOfString:@" " withString:@""];
    NSString *app = [name isEqual:@"Electron"] ? @"" : [NSString stringWithFormat:@"%@/%@ ", name, package[@"version"]];
    return [NSString stringWithFormat:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) %@Chrome/%@ "
        @"Electron/%@ Safari/537.36", app, chrome, electron];
}

// As the app sees them: the program and what it was given, but for what LaunchServices adds
static NSArray *argumentsOf(int argc, char **argv) {
    NSMutableArray *arguments = [NSMutableArray array];
    for (int i = 0; i < argc; i++) {
        NSString *each = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:argv[i] length:strlen(argv[i])];
        if (i == 0 || ![each hasPrefix:@"-psn_"]) [arguments addObject:each ?: @""];
    }
    return arguments;
}

__attribute__((visibility("default"))) int EHCoreMain(int argc, char **argv, char **envp, const EHStart *start) {
    @autoreleasepool {
        EHTakeEnvironment();            // first, and nothing in it is a switch
        signal(SIGPIPE, SIG_IGN);       // Node may close its end first

        char why[WhySize], payload[PATH_MAX], script[PATH_MAX];
        if (EHNodeImagesCheck(start->node, why, sizeof why)) return refuse(start, "cxx-runtime", "the C++ runtime", why);
        if (start->node->modules != NODE_MODULE_VERSION) {
            snprintf(why, sizeof why, "it has module version %lld, and this runtime needs %d", (long long)start->node->modules, NODE_MODULE_VERSION);
            return refuse(start, "node", "Node", why);
        }
        NSError *error = nil;
        if (!EHHasWebKit(start->run.webkit ? @(start->run.webkit) : nil, &error)) return refuse(start, "webkit", "WebKit", reasonOf(error));
        if (!EHEntry(start->receipt, start->resources, payload, script, why, sizeof why)) return refuse(start, NULL, "the app", why);

        Dl_info here;
        NSString *scripts = dladdr((const void *)EHCoreMain, &here)
            ? [[@(here.dli_fname) stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"js"] : nil;
        const EHJSON *presented = EHJSONMember(EHReceiptRoot(start->receipt), "environment");
        const char *chromeText = EHJSONString(EHJSONMember(presented, "process.versions.chrome"));
        NSString *electron = @(EHReceiptVersion(start->receipt)), *chrome = chromeText ? @(chromeText) : nil;
        NSString *resources = @(start->resources), *appPath = @(payload), *main = @(script);
        if (!scripts || !chrome || !resources || !appPath || !main) return refuse(start, NULL, "the app", "its paths or its versions can't be read");
        NSDictionary *package = packageOf(appPath, start->receipt);
        NSArray *arguments = argumentsOf(argc, argv);

        // platform: before any object of AppKit's, or windows lose their round corners (electron/upstream/runtime/host/main.m)
        NSApplication *application = [NSApplication sharedApplication];
        // Started through a link to its executable it has no main bundle, and so would have no windows
        if (![[NSBundle mainBundle] bundleIdentifier]) [application setActivationPolicy:NSApplicationActivationPolicyRegular];

        __block EHApp *app = nil;
        void (^observe)(NSString *, NSDictionary *) = [[^(NSString *kind, NSDictionary *fields) {
            [(EHAcceptance *)[app acceptor] note:kind fields:fields];
        } copy] autorelease];
        id<EHEngine> engine = EHMakeEngine(@"wk", @{@"bundleId": @(start->run.bundleId), @"scripts": scripts, @"argv": arguments,
            @"versions": @{@"electron": electron, @"chrome": chrome, @"node": @(start->node->version)}, @"env": EHKeptEnvironment(),
            @"systemVersion": [NSDictionary dictionaryWithContentsOfFile:@EHSystemPlist][@"ProductVersion"] ?: @"10.9.5",
            @"observe": observe}, &error);
        if (!engine) return refuse(start, NULL, "Recaulk's Electron runtime", reasonOf(error));

        app = [[EHApp alloc] initWithEngine:engine];        // for as long as the process runs, as is what follows
        [app setCreatesChildren:YES];
        [app setResourcePath:resources];
        [app setUserAgent:userAgent(package, electron, chrome)];
        [app setWillStart:^NSString *(BOOL snapshot) {
            EHAcceptance *acceptance = [EHAcceptance acceptanceWithState:start->launched(snapshot) start:start];
            [app setAcceptor:acceptance];
            return acceptance ? nil : @"There is no memory for what it may do.";
        }];

        EHChildMainProcess *node = [[EHChildMainProcess alloc]
            initWithNodePath:[@(start->node->prefix) stringByAppendingPathComponent:@"bin/node"] insertLibraries:nil];
        [node setDelegate:app];
        [app setMainProcess:node];
        if (![node startWithEntry:[scripts stringByAppendingPathComponent:@"bootstrap.js"] values:@{
                @"asksToStart": @YES, @"attributed": @YES, @"electron": electron, @"chrome": chrome, @"entry": main, @"argv": arguments,
                @"appPath": appPath, @"resourcePath": resources,
                @"bundlePath": [[resources stringByDeletingLastPathComponent] stringByDeletingLastPathComponent],
                @"userAgent": [app userAgent], @"appName": package[@"name"], @"appVersion": package[@"version"]} error:&error])
            return refuse(start, "node", "Node", reasonOf(error));
        [application setDelegate:app];
        [application run];
    }
    return 0;
}
