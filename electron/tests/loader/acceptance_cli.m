// spec: electron/runtime/host/EHAcceptance.h -- one JSON request a line on standard input, one JSON answer a line on standard
//       output, for test_acceptance.py. A request with "thread" is asked on another thread
#import "EHAcceptance.h"
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// EHObserve.c is built with this for write, and it waits while GATE is locked
static pthread_mutex_t gate = PTHREAD_MUTEX_INITIALIZER;
ssize_t eh_test_write(int f, const void *bytes, size_t n);
ssize_t eh_test_write(int f, const void *bytes, size_t n) {
    pthread_mutex_lock(&gate);
    pthread_mutex_unlock(&gate);
    return write(f, bytes, n);
}

// The C library is built with these. FAILING is which allocation of the main thread's from now on fails; 0: none
static long failing;
static int fails(void) { return pthread_main_np() && failing && !--failing; }
void *eh_test_malloc(size_t n);
void *eh_test_calloc(size_t n, size_t size);
void *eh_test_realloc(void *p, size_t n);
void *eh_test_malloc(size_t n) { return fails() ? NULL : malloc(n); }
void *eh_test_calloc(size_t n, size_t size) { return fails() ? NULL : calloc(n, size); }
void *eh_test_realloc(void *p, size_t n) { return fails() ? NULL : realloc(p, n); }

// EHAcceptance.m is built with this for EHAcceptCreation. ANSWER is what the library is to have accepted with, "" for nothing
static const char *answer;
int eh_test_accept(EHAppState *app, const EHJSON *creation, char classId[64], EHJSON **effective, char *why, size_t size);
int eh_test_accept(EHAppState *app, const EHJSON *creation, char classId[64], EHJSON **effective, char *why, size_t size) {
    int ok = EHAcceptCreation(app, creation, classId, effective, why, size);
    if (!answer) return ok;
    EHJSONFree(*effective);
    *effective = EHJSONParse(answer, strlen(answer), 0, NULL, 0);
    return 1;
}

static EHAcceptance *acceptance;
static EHAppState *plain;               // the same, asked directly
static NSMutableArray *accepted;
static EHStart start;

static NSString *replaced(NSString *text) {
    if ([text isEqualToString:@"<lone>"]) return [NSString stringWithCharacters:(const unichar[]){'x', 0xd800} length:2];
    if ([text isEqualToString:@"<nul>"]) return [NSString stringWithCharacters:(const unichar[]){'x', 0, 'y'} length:3];
    return text;
}

// What JSON has no words for, and all of it changeable, as an app's own is.
static id lively(id x) {
    if ([x isKindOfClass:[NSArray class]]) {
        NSMutableArray *out = [NSMutableArray array];
        for (id i in x) [out addObject:lively(i)];
        return out;
    }
    if ([x isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *out = [NSMutableDictionary dictionary];
        for (NSString *k in x) out[replaced(k)] = lively(x[k]);
        return out;
    }
    if ([x isEqual:@"<date>"]) return [NSDate date];
    if ([x isEqual:@"<nan>"]) return @(0.0 / 0.0);
    if ([x isEqual:@"<third>"]) return @(1.0 / 3);
    if ([x isEqual:@"<deep>"]) {
        NSMutableArray *a = [NSMutableArray array], *b = [NSMutableArray arrayWithObject:a];
        [a addObject:b];        // each in the other
        return b;
    }
    return [x isKindOfClass:[NSString class]] ? replaced(x) : x;
}

static NSDictionary *begin(NSDictionary *r) {
    static char why[1000];
    static NSMutableData *digest;
    const EHContent *content = r[@"directory"] ? EHContentOpen([r[@"directory"] UTF8String], why, sizeof why) : EHContentBuiltIn();
    NSData *text = [r[@"receipt"] dataUsingEncoding:NSUTF8StringEncoding];
    EHReceipt *receipt = EHReceiptRead([text bytes], [text length], content, why, sizeof why);
    if (!receipt) return @{@"ok": @NO, @"why": @(why)};
    EHAppState *state = EHAppStateMake(content, receipt);
    plain = EHAppStateMake(content, receipt);
    digest = [[NSMutableData dataWithBytes:EHReceiptDigest(receipt) length:65] retain];
    start.receipt = [r[@"other"] boolValue] ? NULL : receipt;
    start.run = (EHRun){strdup([r[@"id"] UTF8String]), [digest bytes], "20261225.1", NULL, NULL, 0, -1};
    start.resources = strdup([r[@"resources"] UTF8String]);
    accepted = [[NSMutableArray alloc] init];
    acceptance = [[EHAcceptance acceptanceWithState:[r[@"stateless"] boolValue] ? NULL : state
                                              start:[r[@"startless"] boolValue] ? NULL : &start] retain];
    return @{@"ok": @(acceptance != nil)};
}

static id orNull(id x) { return x ?: [NSNull null]; }
static NSString *given(NSDictionary *r, NSString *name) { return r[name] == [NSNull null] ? nil : r[name]; }

static NSDictionary *creation(NSDictionary *r, NSError **error) {
    id asked = r[@"creation"];
    if ([asked isKindOfClass:[NSDictionary class]] && [asked[@"opener"] isKindOfClass:[NSDictionary class]]) {
        id of = asked[@"opener"][@"creation"];      // a number is that of an accepted one
        if ([of isKindOfClass:[NSNumber class]]) asked[@"opener"][@"creation"] = accepted[[of unsignedIntegerValue]];
    }
    EHAcceptedCreation *a = [acceptance acceptCreation:asked error:error];
    BOOL kept = YES;
    if ([asked isKindOfClass:[NSDictionary class]] && [asked[@"explicit"] isKindOfClass:[NSDictionary class]])
        for (NSString *name in asked[@"explicit"]) kept &= [[a preferences][name] isEqual:asked[@"explicit"][name]];
    if ([r[@"change"] boolValue]) {
        asked[@"kind"] = @"webview";
        asked[@"preload"] = @"app.asar/other.js";
        [asked[@"explicit"] removeAllObjects];
        asked[@"explicit"][@"webSecurity"] = @NO;
    }
    if (!a) return @{@"ok": @NO};
    [accepted addObject:a];
    return @{@"ok": @YES, @"accepted": @([accepted count] - 1), @"preferences": orNull([a preferences]), @"kept": @(kept)};
}

static NSDictionary *direct(NSDictionary *r) {
    NSData *text = [NSJSONSerialization dataWithJSONObject:r[@"creation"] options:0 error:NULL];
    EHJSON *asked = EHJSONParse([text bytes], [text length], 0, NULL, 0), *effective = NULL;
    char why[1000], class[64];
    int ok = EHAcceptCreation(plain, asked, class, &effective, why, sizeof why);
    char *said = EHJSONText(effective);
    return @{@"ok": ok ? @YES : @NO, @"why": @(why), @"class": @(class), @"effective": said ? @(said) : [NSNull null]};
}

static NSDictionary *one(NSDictionary *r) {
    NSString *op = r[@"op"];
    NSError *error = nil;
    BOOL ok = YES;
    if ([op isEqualToString:@"begin"]) return begin(r);
    if ([op isEqualToString:@"direct"]) return direct(r);
    if (r[@"answer"]) answer = strdup([r[@"answer"] UTF8String]);
    failing = [r[@"failing"] longValue];
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    if ([op isEqualToString:@"create"]) [out addEntriesFromDictionary:creation(r, &error)];
    else if ([op isEqualToString:@"again"]) out[@"preferences"] = [accepted[[r[@"accepted"] unsignedIntegerValue]] preferences];
    else if ([op isEqualToString:@"made"]) [acceptance creationWasMade:r[@"accepted"] ? accepted[[r[@"accepted"] unsignedIntegerValue]] : nil];
    else if ([op isEqualToString:@"use"]) ok = [acceptance acceptUse:given(r, @"name") item:r[@"item"] error:&error];
    else if ([op isEqualToString:@"preload"]) ok = [acceptance acceptSessionPreload:given(r, @"path") type:given(r, @"type") error:&error];
    else if ([op isEqualToString:@"partition"]) ok = [acceptance acceptPartition:given(r, @"partition") error:&error];
    else if ([op isEqualToString:@"path"]) ok = [acceptance acceptSessionPathWithError:&error];
    else if ([op isEqualToString:@"switch"]) ok = [acceptance acceptSwitch:given(r, @"name") value:given(r, @"value") error:&error];
    else if ([op isEqualToString:@"argument"]) ok = [acceptance acceptArgument:given(r, @"argument") error:&error];
    else if ([op isEqualToString:@"note"]) [acceptance note:r[@"kind"] fields:r[@"fields"]];
    else if ([op isEqualToString:@"block"]) pthread_mutex_lock(&gate);
    else if ([op isEqualToString:@"unblock"]) pthread_mutex_unlock(&gate);
    else if ([op isEqualToString:@"finish"]) {
        NSDate *before = [NSDate date];
        [acceptance finishObservations];
        out[@"seconds"] = @(-[before timeIntervalSinceNow]);
    } else exit(3);
    out[@"left"] = @(failing);          // 0: the allocation that was to fail did
    failing = 0;
    answer = NULL;
    if (!out[@"ok"]) out[@"ok"] = @(ok);
    out[@"error"] = orNull([error localizedDescription]);
    out[@"reason"] = orNull([error localizedFailureReason]);
    out[@"domain"] = orNull([error domain]);
    return out;
}

static void *elsewhere(void *box) {
    @autoreleasepool {
        NSMutableDictionary *r = box;
        r[@"said"] = one(r);
    }
    return NULL;
}

// spec: the stage 2 plan's Global Constraints -- a fault here leaves no crash report
static void raised(NSException *e) { fprintf(stderr, "acceptance_cli: %s\n", [[e description] UTF8String]); _exit(70); }
static void fault(int number) { (void)number; _exit(71); }

int main(void) {
    static const int numbers[] = {SIGALRM, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE, SIGABRT};
    static char stack[65536];       // of its own, for a fault that is the stack's end
    stack_t other = {.ss_sp = stack, .ss_size = sizeof stack};
    struct sigaction action = {.sa_handler = fault, .sa_flags = SA_ONSTACK};
    if (sigaltstack(&other, NULL)) return 3;
    for (size_t i = 0; i < sizeof numbers / sizeof *numbers; i++) if (sigaction(numbers[i], &action, NULL)) return 3;
    NSSetUncaughtExceptionHandler(raised);
    char *line = NULL;
    size_t room = 0;
    for (ssize_t n; (n = getline(&line, &room, stdin)) > 0;) {
        alarm(20);      // a call that never returns
        @autoreleasepool {
            NSMutableDictionary *r = lively([NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:(NSUInteger)n]
                                                                            options:0 error:NULL]);
            NSDictionary *said;
            if (r[@"thread"]) {
                pthread_t t;
                if (pthread_create(&t, NULL, elsewhere, r) || pthread_join(t, NULL)) exit(3);
                said = r[@"said"];
            } else said = one(r);
            NSData *text = [NSJSONSerialization dataWithJSONObject:said options:0 error:NULL];
            if (!text) exit(3);
            fwrite([text bytes], 1, [text length], stdout);
            putchar('\n');
            fflush(stdout);
        }
        alarm(0);
    }
    return 0;
}
