#import <mach-o/getsect.h>
#import <mach-o/ldsyms.h>
#import "engine_host.h"
#import "outside.h"
#import "wk_scripts.h"

NSString *carried(NSString *section) {
    unsigned long size = 0;
    const uint8_t *bytes = getsectiondata(&_mh_execute_header, "__SCRIPTS", [section UTF8String], &size);
    return bytes ? [[[NSString alloc] initWithBytes:bytes length:size encoding:NSUTF8StringEncoding] autorelease] : nil;
}

NSString *wkScripts(void) {
    NSString *directory = [gDirectory stringByAppendingPathComponent:@"js"];
    [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    NSDictionary *files = @{@"__clone": @"clone.js", @"__common": @"world-common.js", @"__page": @"world-page.js",
                            @"__preload": @"world-preload.js", @"__private": @"world-private.js", @"__surface": @"sandbox-surface.json"};
    for (NSString *section in files) {
        CHECK([carried(section) writeToFile:[directory stringByAppendingPathComponent:files[section]] atomically:NO encoding:NSUTF8StringEncoding
                                      error:NULL], @"%@", section);
    }
    return directory;
}

// Task 9's review -- a load that never ends is the engine's fault, unless a plain WKWebView can't load the same now and launchd said in the last
// minute that it has no more files (0x18, EMFILE)
static BOOL macIsFull(void) {
    WKWebViewConfiguration *configuration = [[[WKWebViewConfiguration alloc] init] autorelease];
    [configuration setWebsiteDataStore:[WKWebsiteDataStore nonPersistentDataStore]];
    WKWebView *plain = [[[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100) configuration:configuration] autorelease];
    [plain loadRequest:requestFor(served(@"page"))];
    NSDate *began = [NSDate date];
    BOOL loads = turn(30, ^BOOL { return ![plain isLoading]; });
    [plain _close];
    printf("  a plain WKWebView: %s after %.1f s\n", loads ? "shown" : "nothing", -[began timeIntervalSinceNow]);
    if (loads) return NO;
    NSString *log = [[[NSString alloc] initWithData:[NSData dataWithContentsOfFile:@"/var/log/system.log" options:NSDataReadingMappedIfSafe error:NULL] encoding:NSISOLatin1StringEncoding] autorelease];
    NSDateFormatter *minutes = [[[NSDateFormatter alloc] init] autorelease];
    [minutes setLocale:[[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"] autorelease]];
    [minutes setDateFormat:@"MMM d HH:mm"];
    NSArray *now = @[[minutes stringFromDate:[NSDate date]], [minutes stringFromDate:[NSDate dateWithTimeIntervalSinceNow:-60]], [minutes stringFromDate:[NSDate dateWithTimeIntervalSinceNow:-120]]];
    for (NSString *line in [[log componentsSeparatedByString:@"\n"] reverseObjectEnumerator]) {
        if (![line length]) continue;
        NSString *plainer = [line stringByReplacingOccurrencesOfString:@"  " withString:@" "];   // "Dec  6"
        BOOL recent = NO;
        for (NSString *minute in now) recent |= [plainer hasPrefix:minute];
        if (!recent && [line hasPrefix:@"\t"]) continue;
        if (!recent) return NO;
        if ([line rangeOfString:@"launchd"].location != NSNotFound && [line rangeOfString:@"0x18"].location != NSNotFound) {
            printf("  %s\n", [line UTF8String]);
            return YES;
        }
    }
    return NO;
}

EHWKEngine *wkTestEngine(void) {
    gMacIsFull = macIsFull;
    EHWKEngine *engine = [EHWKEngine engineForTests];
    [engine setRunsWithoutReceipt:YES];   // most cases state no preferences
    NSError *error = nil;
    CHECK([engine readScripts:wkScripts() error:&error], @"%@", error);
    [[engine setup] setVersions:@{@"electron": @"44.12.2", @"node": @"24.6.0"}];
    [[engine setup] setSystemVersion:@"10.9.5"];
    return engine;
}

static NSString *json(id object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL];
    return [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
}
NSDictionary *wireOf(EHIPCPayload *payload) {
    NSData *data = [[payload wire] dataUsingEncoding:NSUTF8StringEncoding];
    return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
}
id firstArgument(EHIPCPayload *message, NSString *channel) {
    NSDictionary *wire = wireOf(message);
    return [wire[@"channel"] isEqual:channel] ? [EHWKCloneValue(wire[@"args"]) firstObject] : nil;
}
EHIPCPayload *wkEvent(NSString *channel, NSArray *args) {
    return [EHIPCPayload payloadWithWire:json(@{@"channel": channel, @"args": EHWKCloneText(args)})];
}
EHIPCPayload *wkAnswerText(NSString *text) { return [EHIPCPayload payloadWithWire:json(@{@"value": text})]; }
EHIPCPayload *wkAnswer(id value) { return wkAnswerText(EHWKCloneText(value)); }
EHIPCPayload *wkInvokeReplyText(NSNumber *requestId, NSString *text) {
    return [EHIPCPayload payloadWithWire:json(@{@"requestId": requestId, @"ok": @YES, @"value": text})];
}
EHIPCPayload *wkInvokeReply(NSNumber *requestId, id value, NSString *error) {
    return [EHIPCPayload payloadWithWire:json(@{@"requestId": requestId, @"ok": @(!error), @"value": error ?: EHWKCloneText(value)})];
}
NSString *wkResultOf(EHIPCPayload *result) { return [EHWKCloneValue([result wire]) description]; }

int wkMain(int argc, char **argv, const EHCase *cases, size_t count, const EHForms *forms, unsigned seconds, void (^before)(void)) {
    if (argc < 3) { fprintf(stderr, "usage: %s PORT DIR [CASE...]\n", argv[0]); return 2; }
    // spec: engine.m main -- the same, for the same reasons
    if (!getenv("ENGINE_HOME_SET")) {
        setenv("ENGINE_HOME_SET", "1", 1);
        setenv("CFFIXED_USER_HOME", argv[2], 1);
        setenv("MallocScribble", "1", 1);
        execv(argv[0], argv);
        perror("wkMain: execv");
        return 2;
    }
    alarm(seconds);
    @autoreleasepool {
        gServer = [[NSString stringWithFormat:@"http://127.0.0.1:%s/", argv[1]] retain];
        gDirectory = [@(argv[2]) retain];
        [[NSApplication sharedApplication] setActivationPolicy:NSApplicationActivationPolicyProhibited];
        gOutside = [[NSMutableArray alloc] init];
        if (!standInForOutside(gOutside)) return 2;
        gForms = forms;
        gEngine = [wkTestEngine() retain];
        for (size_t i = 0; i < count; i++) {
            BOOL wanted = argc == 3;
            for (int j = 3; j < argc; j++) wanted |= strcmp(argv[j], cases[i].name) == 0;
            if (!wanted) continue;
            gCase = cases[i].name;
            gNotRun = NULL;
            int failures = gFailures;
            if (before) before();
            @autoreleasepool {
                @try { cases[i].run(); }
                @catch (NSException *e) { CHECK(NO, @"%@", e); }
                CHECK([[NSApp windows] count] == 0);
            }
            BOOL failed = gFailures > failures;
            const char *why = failed ? gFirstFailure : gNotRun ?: "";
            printf("CASE wk %s %s%s%s\n", gCase, failed ? "FAIL" : gNotRun ? "NOTRUN" : "PASS", *why ? " " : "", why);
            fflush(stdout);
        }
    }
    return gFailures ? 1 : 0;
}
