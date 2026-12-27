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

EHWKEngine *wkTestEngine(void) {
    EHWKEngine *engine = [EHWKEngine engineForTests];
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
