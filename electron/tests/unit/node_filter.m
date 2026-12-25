// platform: 10.9 x86_64 -- Foundation only: no window, no Node
// spec: electron/runtime/node/EHNodeHost.h -- what EHNodeFilterEnvironment and EHNodeFilterArguments let through
//
//   usage: node_filter CASE     runs one case, in a process of its own: each changes the environment. Exit 0: it passed
//          node_filter          lists the cases
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include "EHNodeHost.h"

static int gFailures;
#define CHECK(condition) do { if (!(condition)) { gFailures++; printf("line %d: %s\n", __LINE__, #condition); } } while (0)
static BOOL is(const char *name, const char *value) {
    const char *now = getenv(name);
    BOOL same = value ? now && strcmp(now, value) == 0 : now == NULL;
    if (!same) printf("%s is %s, not %s\n", name, now ?: "unset", value ?: "unset");
    return same;
}
// What stderr gets while work runs
static NSString *errorsFrom(void (^work)(void)) {
    int ends[2], old = dup(2);
    pipe(ends);
    dup2(ends[1], 2);
    close(ends[1]);
    work();
    dup2(old, 2);
    close(old);
    NSData *data = [[[[NSFileHandle alloc] initWithFileDescriptor:ends[0] closeOnDealloc:YES] autorelease] readDataToEndOfFile];
    return [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
}
static BOOL blocked(int signal) {
    sigset_t mask;
    pthread_sigmask(SIG_SETMASK, NULL, &mask);
    return sigismember(&mask, signal) == 1;
}
static NSString *arguments(NSArray *given, unsigned flags) {
    int argc = (int)[given count];
    char *argv[argc], *out[argc];
    for (int i = 0; i < argc; i++) argv[i] = (char *)[given[i] UTF8String];
    int count = EHNodeFilterArguments(argc, argv, flags, out);
    NSMutableArray *kept = [NSMutableArray array];
    for (int i = 0; i < count; i++) {
        [kept addObject:@(out[i])];
        BOOL own = NO;
        for (int j = 0; j < argc; j++) own |= out[i] == argv[j];
        CHECK(own);
    }
    return [kept componentsJoinedByString:@" "];
}

static void options_kept(void) {
    setenv("NODE_OPTIONS", "  --require /x.js --max-http-header-size=1234   --http-parser=llhttp -r x --max-http-header-sizes=9", 1);
    setenv("NODE_EXTRA_CA_CERTS", "/ca", 1);
    setenv("NODE_REPL_EXTERNAL_MODULE", "/m", 1);
    NSString *said = errorsFrom(^{ EHNodeFilterEnvironment(EHNodeOptionsVariable); });
    CHECK(is("NODE_OPTIONS", "--max-http-header-size=1234 --http-parser=llhttp"));
    CHECK(is("NODE_EXTRA_CA_CERTS", "/ca"));
    CHECK(is("NODE_REPL_EXTERNAL_MODULE", "/m"));
    CHECK([[said componentsSeparatedByString:@"\n"] count] == 2);   // one line
    for (NSString *dropped in @[@"--require", @"/x.js", @"-r", @" x", @"--max-http-header-sizes=9"])
        CHECK([said rangeOfString:dropped].length > 0);
}
static void options_all_dropped(void) {
    setenv("NODE_OPTIONS", "--expose-internals", 1);
    errorsFrom(^{ EHNodeFilterEnvironment(EHNodeOptionsVariable); });
    CHECK(is("NODE_OPTIONS", NULL));
}
static void options_harmless_is_silent(void) {
    setenv("NODE_OPTIONS", "--http-parser=llhttp", 1);
    CHECK([errorsFrom(^{ EHNodeFilterEnvironment(EHNodeOptionsVariable); }) length] == 0);
    CHECK(is("NODE_OPTIONS", "--http-parser=llhttp"));
}
static void options_newline(void) {
    // Only spaces separate, for Node as for the filter: the whole word goes, by its name.
    setenv("NODE_OPTIONS", "--require=/x\n--http-parser=llhttp --max-http-header-size=1\t--require=/x", 1);
    NSString *said = errorsFrom(^{ EHNodeFilterEnvironment(EHNodeOptionsVariable); });
    CHECK(is("NODE_OPTIONS", "--max-http-header-size=1\t--require=/x"));
    CHECK([[said componentsSeparatedByString:@"\n"] count] == 2);   // still one line
}
static void options_quoted(void) {
    // Node joins what double quotes hold and drops the quotes, so a quoted name must not pass as another one.
    setenv("NODE_OPTIONS", "\"--require\" /x.js --http-parser=\"a --require /x.js\"", 1);
    errorsFrom(^{ EHNodeFilterEnvironment(EHNodeOptionsVariable); });
    CHECK(is("NODE_OPTIONS", NULL));
}
static void options_fuse_off(void) {
    for (NSString *name in @[@"NODE_OPTIONS", @"NODE_EXTRA_CA_CERTS", @"NODE_REPL_EXTERNAL_MODULE"])
        setenv([name UTF8String], "--max-http-header-size=1234", 1);
    EHNodeFilterEnvironment(0);
    CHECK(is("NODE_OPTIONS", NULL));
    CHECK(is("NODE_EXTRA_CA_CERTS", NULL));
    CHECK(is("NODE_REPL_EXTERNAL_MODULE", NULL));
}
static void set_aside(void) {
    setenv("OPENSSL_CONF", "/o", 1);
    setenv("SSL_CERT_FILE", "", 1);
    unsetenv("SSL_CERT_DIR");
    setenv("EH_KEPT_SSL_CERT_DIR", "/planted", 1);
    EHNodeFilterEnvironment(EHNodeOptionsVariable | EHNodeInspect);
    CHECK(is("OPENSSL_CONF", NULL));
    CHECK(is("SSL_CERT_FILE", NULL));
    CHECK(is("SSL_CERT_DIR", NULL));
    CHECK(strcmp(EHNodeFilterKept("OPENSSL_CONF") ?: "nothing", "/o") == 0);
    CHECK(strcmp(EHNodeFilterKept("SSL_CERT_FILE") ?: "nothing", "") == 0);   // set but empty is still set
    CHECK(EHNodeFilterKept("SSL_CERT_DIR") == NULL);
    CHECK(EHNodeFilterKept("HOME") == NULL);
    CHECK(strcmp(EHNodeFilterKept("OPENSSL_CONF") ?: "nothing", "/o") == 0);  // again
    extern char **environ;
    for (char **e = environ; *e; e++) CHECK(strncmp(*e, "EH_KEPT", 7) != 0);
}
static void own_names_removed(void) {
    // What the runtime once passed to its child. By name: another EH_ variable is the user's
    NSArray *own = @[@"EH_APP_NAME", @"EH_APP_PATH", @"EH_APP_VERSION", @"EH_BUNDLE_PATH", @"EH_DEFAULT_UA", @"EH_IPC_FD",
                     @"EH_RESOURCE_PATH"];
    for (NSString *name in [own arrayByAddingObjectsFromArray:@[@"EH_OTHER", @"EH_APP_NAMES", @"EH_APP", @"EH_DEBUG"]])
        setenv([name UTF8String], "x", 1);
    EHNodeFilterEnvironment(EHNodeOptionsVariable | EHNodeInspect);
    for (NSString *name in own) CHECK(is([name UTF8String], NULL));
    for (NSString *name in @[@"EH_OTHER", @"EH_APP_NAMES", @"EH_APP", @"EH_DEBUG"]) CHECK(is([name UTF8String], "x"));
}
static void others_untouched(void) {
    setenv("NODE_DEBUG", "x", 1);
    setenv("EH_OTHER", "y", 1);
    unsetenv("NODE_OPTIONS");
    EHNodeFilterEnvironment(0);
    CHECK(is("NODE_DEBUG", "x"));
    CHECK(is("EH_OTHER", "y"));
    CHECK(is("NODE_OPTIONS", NULL));
}
static void signal_blocked(void) {
    EHNodeFilterEnvironment(EHNodeOptionsVariable | EHNodeInspect);
    CHECK(!blocked(SIGUSR1));
    EHNodeFilterEnvironment(EHNodeOptionsVariable);
    CHECK(blocked(SIGUSR1));
    CHECK(!blocked(SIGUSR2) && !blocked(SIGTERM));
    kill(getpid(), SIGUSR1);   // or its default action would end this program
}
static void arguments_kept(void) {
    NSArray *all = @[@"/A", @"-psn_0_123", @"file", @"--trace-warnings", @"-r", @"/x.js", @"--require=/x.js", @"-e", @"1",
                     @"--expose-internals", @"--diagnostic-dir=/d", @"--dns-result-order=ipv4first", @"--no-deprecation",
                     @"--throw-deprecation", @"--trace-deprecation", @"--no-experimental-global-navigator",
                     @"--trace-warning", @"--trace-warnings-x"];
    NSString *want = @"/A --trace-warnings --diagnostic-dir=/d --dns-result-order=ipv4first --no-deprecation"
                     @" --throw-deprecation --trace-deprecation --no-experimental-global-navigator";
    CHECK([arguments(all, 0) isEqual:want]);
    CHECK([arguments(all, EHNodeOptionsVariable | EHNodeInspect) isEqual:want]);
}
static void arguments_inspect(void) {
    NSArray *all = @[@"/A", @"--debug", @"--debug-brk", @"--debug-port=1", @"--inspect", @"--inspect=0", @"--inspect-brk",
                     @"--inspect-brk-node", @"--inspect-port=1", @"--inspect-publish-uid=http",
                     @"--experimental-network-inspection", @"--experimental-inspector-network-resource",
                     @"--experimental-transform-types"];
    CHECK([arguments(all, EHNodeInspect) isEqual:[all componentsJoinedByString:@" "]]);
    CHECK([arguments(all, EHNodeOptionsVariable) isEqual:@"/A"]);
}
static void arguments_after_dashes(void) {
    // Node parses nothing after "--", so it must stay ahead of what followed it.
    CHECK(([arguments(@[@"/A", @"--", @"--trace-warnings", @"x"], 0) isEqual:@"/A -- --trace-warnings"]));
    CHECK([arguments(@[@"--trace-warnings"], 0) isEqual:@"--trace-warnings"]);   // argv[0], whatever it is
    CHECK([arguments(@[], 0) isEqual:@""]);
}

static unsigned threads(void) {
    thread_act_array_t list;
    mach_msg_type_number_t count = 0;
    task_threads(mach_task_self(), &list, &count);
    for (unsigned i = 0; i < count; i++) mach_port_deallocate(mach_task_self(), list[i]);
    vm_deallocate(mach_task_self(), (vm_address_t)list, count * sizeof *list);
    return count;
}
static void threads_after_webkit(void) {
    unsigned before = threads();
    CHECK(before == 1);
    CHECK(dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_NOW) != NULL);
    printf("threads: %u at start, %u once WebKit is loaded\n", before, threads());
}

static const struct { const char *name; void (*run)(void); } gCases[] = {
#define CASE(name) {#name, name}
    CASE(options_kept), CASE(options_all_dropped), CASE(options_harmless_is_silent), CASE(options_newline),
    CASE(options_quoted), CASE(options_fuse_off), CASE(set_aside), CASE(others_untouched), CASE(own_names_removed),
    CASE(signal_blocked),
    CASE(arguments_kept), CASE(arguments_inspect), CASE(arguments_after_dashes), CASE(threads_after_webkit),
};

int main(int argc, char **argv) {
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
        for (size_t i = 0; i < sizeof gCases / sizeof *gCases; i++) {
            if (argc < 2) puts(gCases[i].name);
            else if (strcmp(argv[1], gCases[i].name) == 0) { gCases[i].run(); return gFailures ? 1 : 0; }
        }
        if (argc < 2) return 0;
    }
    fprintf(stderr, "node_filter: no case %s\n", argv[1]);
    return 2;
}
