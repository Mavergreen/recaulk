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
#include "EHNodeFilter.h"

static int gFailures;
#define CHECK(condition) do { if (!(condition)) { gFailures++; printf("line %d: %s\n", __LINE__, #condition); } } while (0)
static BOOL is(const char *name, const char *value) {
    const char *now = getenv(name);
    BOOL same = value ? now && strcmp(now, value) == 0 : now == NULL;
    if (!same) printf("%s is %s, not %s\n", name, now ?: "unset", value ?: "unset");
    return same;
}
static EHNodeKept gKept;
static void filter(unsigned flags) { CHECK(EHNodeFilterEnvironment(EHNodeFilterApp, flags, &gKept, NULL) == 0); }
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
        BOOL own = strcmp(out[i], "node") == 0;
        for (int j = 0; j < argc; j++) own |= out[i] == argv[j];
        CHECK(own);
    }
    return [kept componentsJoinedByString:@" "];
}

static void options_kept(void) {
    setenv("NODE_OPTIONS", "  --require /x.js --max-http-header-size=1234   --http-parser=llhttp -r x --max-http-header-sizes=9", 1);
    setenv("NODE_EXTRA_CA_CERTS", "/ca", 1);
    setenv("NODE_REPL_EXTERNAL_MODULE", "/m", 1);
    NSString *said = errorsFrom(^{ filter(EHFuseNodeOptions); });
    CHECK(is("NODE_OPTIONS", "--max-http-header-size=1234 --http-parser=llhttp"));
    CHECK(is("NODE_EXTRA_CA_CERTS", "/ca"));
    CHECK(is("NODE_REPL_EXTERNAL_MODULE", "/m"));
    CHECK([[said componentsSeparatedByString:@"\n"] count] == 2);   // one line
    for (NSString *dropped in @[@"--require", @"/x.js", @"-r", @" x", @"--max-http-header-sizes=9"])
        CHECK([said rangeOfString:dropped].length > 0);
}
static void options_all_dropped(void) {
    setenv("NODE_OPTIONS", "--expose-internals", 1);
    errorsFrom(^{ filter(EHFuseNodeOptions); });
    CHECK(is("NODE_OPTIONS", NULL));
}
static void options_harmless_is_silent(void) {
    setenv("NODE_OPTIONS", "--http-parser=llhttp", 1);
    CHECK([errorsFrom(^{ filter(EHFuseNodeOptions); }) length] == 0);
    CHECK(is("NODE_OPTIONS", "--http-parser=llhttp"));
}
static void options_newline(void) {
    // Only spaces separate, for Node as for the filter: the whole word goes, by its name.
    setenv("NODE_OPTIONS", "--require=/x\n--http-parser=llhttp --max-http-header-size=1\t--require=/x", 1);
    NSString *said = errorsFrom(^{ filter(EHFuseNodeOptions); });
    CHECK(is("NODE_OPTIONS", "--max-http-header-size=1\t--require=/x"));
    CHECK([[said componentsSeparatedByString:@"\n"] count] == 2);   // still one line
}
static void options_quoted(void) {
    // Node joins what double quotes hold and drops the quotes, so a quoted name must not pass as another one.
    setenv("NODE_OPTIONS", "\"--require\" /x.js --http-parser=\"a --require /x.js\"", 1);
    errorsFrom(^{ filter(EHFuseNodeOptions); });
    CHECK(is("NODE_OPTIONS", NULL));
}
static void options_fuse_off(void) {
    for (NSString *name in @[@"NODE_OPTIONS", @"NODE_EXTRA_CA_CERTS", @"NODE_REPL_EXTERNAL_MODULE"])
        setenv([name UTF8String], "--max-http-header-size=1234", 1);
    filter(0);
    CHECK(is("NODE_OPTIONS", NULL));
    CHECK(is("NODE_EXTRA_CA_CERTS", NULL));
    CHECK(is("NODE_REPL_EXTERNAL_MODULE", NULL));
}
static const char *kept(const char *name) {
    for (int i = 0; i < EHNodeKeptCount; i++)
        if (strcmp(gKept.variables[i].name, name) == 0) return gKept.variables[i].value ?: "unset";
    return "no such name";
}
static void setAll(void) {
    setenv("OPENSSL_CONF", "/o", 1);
    setenv("OPENSSL_MODULES", "/m", 1);
    setenv("OPENSSL_ENGINES", "/e", 1);
    setenv("SSL_CERT_FILE", "", 1);
    unsetenv("SSL_CERT_DIR");
}
static void set_aside(void) {
    setAll();
    filter(EHFuseNodeOptions | EHFuseInspect);
    for (NSString *name in @[@"OPENSSL_CONF", @"OPENSSL_MODULES", @"OPENSSL_ENGINES", @"SSL_CERT_FILE", @"SSL_CERT_DIR"])
        CHECK(is([name UTF8String], NULL));
    CHECK(strcmp(kept("OPENSSL_CONF"), "/o") == 0);
    CHECK(strcmp(kept("OPENSSL_MODULES"), "/m") == 0);
    CHECK(strcmp(kept("OPENSSL_ENGINES"), "/e") == 0);
    CHECK(strcmp(kept("SSL_CERT_FILE"), "") == 0);   // set but empty is still set
    CHECK(strcmp(kept("SSL_CERT_DIR"), "unset") == 0);
    CHECK(gKept.mode == EHNodeFilterApp && gKept.flags == (EHFuseNodeOptions | EHFuseInspect));
}
static void node_mode_sets_one_aside(void) {
    setAll();
    CHECK(EHNodeFilterEnvironment(EHNodeFilterNode, 0, &gKept, NULL) == 0);
    CHECK(is("OPENSSL_CONF", NULL) && strcmp(kept("OPENSSL_CONF"), "/o") == 0);
    CHECK(is("OPENSSL_MODULES", "/m") && is("OPENSSL_ENGINES", "/e") && is("SSL_CERT_FILE", ""));
    CHECK(strcmp(kept("SSL_CERT_FILE"), "unset") == 0);
    CHECK(!blocked(SIGUSR1));
    CHECK(gKept.mode == EHNodeFilterNode);
}
static void only_once(void) {
    setenv("OPENSSL_CONF", "/o", 1);
    filter(0);
    EHNodeKept second = gKept;
    char *error = NULL;
    setenv("NODE_OPTIONS", "--later", 1);
    CHECK(EHNodeFilterEnvironment(EHNodeFilterApp, 0, &second, &error) == -1);
    CHECK(error && strcmp(error, "the environment was filtered already") == 0);
    CHECK(is("NODE_OPTIONS", "--later"));
    CHECK(strcmp(kept("OPENSSL_CONF"), "/o") == 0 && strcmp(second.variables[0].value ?: "", "/o") == 0);
}
static void no_such_mode(void) {
    char *error = NULL;
    CHECK(EHNodeFilterEnvironment(0, 0, &gKept, &error) == -1 && error && gKept.mode == 0);
}
static const char kOptions[] = "--require /x.js --max-http-header-size=1";
static void node_mode_from_another_program(void) {
    setenv("NODE_OPTIONS", kOptions, 1);
    setenv("NODE_REPL_EXTERNAL_MODULE", "/m", 1);
    setenv("NODE_EXTRA_CA_CERTS", "/ca", 1);
    NSString *said = errorsFrom(^{ EHNodeFilterEnvironment(EHNodeFilterNode, EHFuseNodeOptions, &gKept, NULL); });
    CHECK(is("NODE_OPTIONS", NULL) && is("NODE_REPL_EXTERNAL_MODULE", NULL) && is("NODE_EXTRA_CA_CERTS", "/ca"));
    CHECK([[said componentsSeparatedByString:@"\n"] count] == 2);   // one line
}
// The control of the one above: a second process of this program, whose parent is this one
static void node_mode_from_this_program(void) {
    const char *role = getenv("NODE_FILTER_CHILD");
    if (!role) {
        setenv("NODE_FILTER_CHILD", "on", 1);
        setenv("NODE_OPTIONS", kOptions, 1);
        setenv("NODE_REPL_EXTERNAL_MODULE", "/m", 1);
        setenv("NODE_EXTRA_CA_CERTS", "/ca", 1);
        for (int i = 0; i < 2; i++) {
            extern char **environ;
            char *argv[] = {(char *)[[[NSBundle mainBundle] executablePath] UTF8String], (char *)__func__, NULL};
            pid_t child;
            int status = -1;
            CHECK(posix_spawn(&child, argv[0], NULL, NULL, argv, environ) == 0);
            waitpid(child, &status, 0);
            CHECK(status == 0);
            setenv("NODE_FILTER_CHILD", "off", 1);
        }
        return;
    }
    BOOL on = strcmp(role, "on") == 0;
    NSString *said = errorsFrom(^{ EHNodeFilterEnvironment(EHNodeFilterNode, on ? EHFuseNodeOptions : 0, &gKept, NULL); });
    CHECK([said length] == 0);
    CHECK(is("NODE_OPTIONS", on ? kOptions : NULL));
    CHECK(is("NODE_EXTRA_CA_CERTS", on ? "/ca" : NULL));
    CHECK(is("NODE_REPL_EXTERNAL_MODULE", "/m"));
}
static void twice_in_the_environment(void) {
    // setenv would change the first only, and a child may read the last
    extern char **environ;
    char *twice[] = {(char *)"NODE_OPTIONS=--require=/x --http-parser=a", (char *)"HOME=/h", (char *)"NODE_OPTIONS=--require=/x", NULL};
    environ = twice;
    errorsFrom(^{ filter(EHFuseNodeOptions); });
    int found = 0;
    for (char **e = environ; *e; e++) if (strncmp(*e, "NODE_OPTIONS=", 13) == 0) {
        found++;
        CHECK(strcmp(*e, "NODE_OPTIONS=--http-parser=a") == 0);
    }
    CHECK(found == 1);
}
static void inserted_libraries_removed(void) {
    #define APP "/a b/X.app/Contents/Resources/"
    const char *keep = "/u/mine.dylib:" APP "preload/deep/a.dylib:" APP "other.dylib:/x/libobjcShim.dylib:" APP "preload/.dylibs";
    char all[1024];
    snprintf(all, sizeof all, "%slibobjcShim.dylib:%s:%spreload/a.dylib", APP, keep, APP);
    setenv("DYLD_INSERT_LIBRARIES", all, 1);
    filter(0);
    CHECK(is("DYLD_INSERT_LIBRARIES", keep));
}
static void inserted_libraries_twice(void) {
    // The runtime added its entry behind an inherited one. Each is cleaned where it stands, and an empty one goes
    extern char **environ;
    char *twice[] = {(char *)"DYLD_INSERT_LIBRARIES=/u/mine.dylib", (char *)"A=1", (char *)"DYLD_INSERT_LIBRARIES=" APP "libobjcShim.dylib",
                     (char *)"DYLD_INSERT_LIBRARIES=" APP "preload/a.dylib:/u/other.dylib", (char *)"B=2", NULL};
    environ = twice;
    filter(0);
    NSMutableArray *left = [NSMutableArray array];
    for (char **e = environ; *e; e++) [left addObject:@(*e)];
    CHECK(([left isEqual:@[@"DYLD_INSERT_LIBRARIES=/u/mine.dylib", @"A=1", @"DYLD_INSERT_LIBRARIES=/u/other.dylib", @"B=2"]]));
}
static void inserted_libraries_all_removed(void) {
    setenv("DYLD_INSERT_LIBRARIES", APP "libobjcShim.dylib:" APP "preload/a.dylib", 1);
    CHECK(EHNodeFilterEnvironment(EHNodeFilterNode, 0, &gKept, NULL) == 0);
    CHECK(is("DYLD_INSERT_LIBRARIES", NULL));
}
static void own_names_removed(void) {
    // What the runtime once passed to its child. By name: another EH_ variable is the user's
    NSArray *own = @[@"EH_APP_NAME", @"EH_APP_PATH", @"EH_APP_VERSION", @"EH_BUNDLE_PATH", @"EH_DEFAULT_UA", @"EH_IPC_FD",
                     @"EH_RESOURCE_PATH"];
    for (NSString *name in [own arrayByAddingObjectsFromArray:@[@"EH_OTHER", @"EH_APP_NAMES", @"EH_APP", @"EH_DEBUG"]])
        setenv([name UTF8String], "x", 1);
    filter(EHFuseNodeOptions | EHFuseInspect);
    for (NSString *name in own) CHECK(is([name UTF8String], NULL));
    for (NSString *name in @[@"EH_OTHER", @"EH_APP_NAMES", @"EH_APP", @"EH_DEBUG"]) CHECK(is([name UTF8String], "x"));
}
static void others_untouched(void) {
    setenv("NODE_DEBUG", "x", 1);
    setenv("EH_OTHER", "y", 1);
    unsetenv("NODE_OPTIONS");
    filter(0);
    CHECK(is("NODE_DEBUG", "x"));
    CHECK(is("EH_OTHER", "y"));
    CHECK(is("NODE_OPTIONS", NULL));
}
static void signal_blocked(void) {
    CHECK(!blocked(SIGUSR1));
    filter(EHFuseNodeOptions);
    CHECK(blocked(SIGUSR1));
    CHECK(!blocked(SIGUSR2) && !blocked(SIGTERM));
    kill(getpid(), SIGUSR1);   // or its default action would end this program
}
static void signal_not_blocked(void) {
    filter(EHFuseNodeOptions | EHFuseInspect);
    CHECK(!blocked(SIGUSR1));
}
static void arguments_kept(void) {
    NSArray *all = @[@"/A", @"-psn_0_123", @"file", @"--trace-warnings", @"-r", @"/x.js", @"--require=/x.js", @"-e", @"1",
                     @"--expose-internals", @"--diagnostic-dir=/d", @"--dns-result-order=ipv4first", @"--no-deprecation",
                     @"--throw-deprecation", @"--trace-deprecation", @"--no-experimental-global-navigator",
                     @"--trace-warning", @"--trace-warnings-x"];
    NSString *want = @"/A --trace-warnings --diagnostic-dir=/d --dns-result-order=ipv4first --no-deprecation"
                     @" --throw-deprecation --trace-deprecation --no-experimental-global-navigator";
    CHECK([arguments(all, 0) isEqual:want]);
    CHECK([arguments(all, EHFuseNodeOptions | EHFuseInspect) isEqual:want]);
}
static void arguments_inspect(void) {
    NSArray *all = @[@"/A", @"--debug", @"--debug-brk", @"--debug-port=1", @"--inspect", @"--inspect=0", @"--inspect-brk",
                     @"--inspect-brk-node", @"--inspect-port=1", @"--inspect-publish-uid=http",
                     @"--experimental-network-inspection", @"--experimental-inspector-network-resource",
                     @"--experimental-transform-types"];
    CHECK([arguments(all, EHFuseInspect) isEqual:[all componentsJoinedByString:@" "]]);
    CHECK([arguments(all, EHFuseNodeOptions) isEqual:@"/A"]);
}
static void arguments_after_dashes(void) {
    // Node parses nothing after "--", so it must stay ahead of what followed it.
    CHECK(([arguments(@[@"/A", @"--", @"--trace-warnings", @"x"], 0) isEqual:@"/A -- --trace-warnings"]));
    CHECK([arguments(@[], 0) isEqual:@""]);
}

static void arguments_first(void) {
    // Whoever starts a program chooses its argv[0], and Node looks for options there
    for (NSString *first in @[@"--env-file=/e", @"--env-file", @"--inspect=0", @"-r", @"--trace-warnings", @"-", @"--"])
        CHECK(([arguments(@[first, @"--trace-warnings"], EHFuseInspect) isEqual:@"node --trace-warnings"]));
    CHECK([arguments(@[@"", @"x"], 0) isEqual:@""]);
    CHECK([arguments(@[@"X--inspect"], 0) isEqual:@"X--inspect"]);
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
    CASE(options_quoted), CASE(options_fuse_off), CASE(set_aside), CASE(node_mode_sets_one_aside),
    CASE(only_once), CASE(no_such_mode), CASE(node_mode_from_another_program), CASE(node_mode_from_this_program),
    CASE(twice_in_the_environment), CASE(inserted_libraries_removed), CASE(inserted_libraries_all_removed), CASE(inserted_libraries_twice), CASE(others_untouched), CASE(own_names_removed),
    CASE(signal_blocked), CASE(signal_not_blocked),
    CASE(arguments_kept), CASE(arguments_inspect), CASE(arguments_after_dashes), CASE(arguments_first), CASE(threads_after_webkit),
};

int main(int argc, char **argv) {
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
        for (size_t i = 0; i < sizeof gCases / sizeof *gCases; i++) {
            if (argc < 2) puts(gCases[i].name);
            else if (strcmp(argv[1], gCases[i].name) == 0) { gCases[i].run(); return gFailures ? 99 : 0; }
        }
        if (argc < 2) return 0;
    }
    fprintf(stderr, "node_filter: no case %s\n", argv[1]);
    return 2;
}
