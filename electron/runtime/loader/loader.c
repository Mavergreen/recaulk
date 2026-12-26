#include "loader.h"
#include "EHObserve.h"
#include "EHRefusal.h"
#include "EHSchema.h"
#include "webkit_order.h"

#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

// spec: tests/electron/loader.sh -- only a test build has these settings, and the shipped one must not have their names
#ifdef EH_LOADER_TEST
#include "loader-test-settings.h"
#else
#define WEBKIT_PLIST EHWebKitPlist
#endif
#ifndef EH_BUILD
#error "EH_BUILD is Recaulk's release, for the observations"
#endif

// platform: whoever opens the next file would get a closed one's number, and what is written to stderr would go there
static void openStandardFiles(void) {
    int f;
    do f = open("/dev/null", O_RDWR); while (f >= 0 && f <= STDERR_FILENO);
    if (f >= 0) close(f);
}

const char *EHWebKitVersionOf(const char *plist, char version[65]) {
    size_t length = 0;
    char *bytes = EHReadFile(plist, 1 << 20, &length, NULL, 0);
    CFDataRef data = bytes ? CFDataCreate(NULL, (const UInt8 *)bytes, (CFIndex)length) : NULL;
    CFPropertyListRef list = data ? CFPropertyListCreateWithData(NULL, data, kCFPropertyListImmutable, NULL, NULL) : NULL;
    CFTypeRef value = list && CFGetTypeID(list) == CFDictionaryGetTypeID() ? CFDictionaryGetValue(list, CFSTR("CFBundleVersion")) : NULL;
    int ok = value && CFGetTypeID(value) == CFStringGetTypeID() && CFStringGetCString(value, version, 65, kCFStringEncodingASCII) && *version;
    // spec: observation-schema.json, version-text
    for (const char *c = version; ok && *c; c++)
        ok = (*c >= '0' && *c <= '9') || (*c >= 'A' && *c <= 'Z') || (*c >= 'a' && *c <= 'z') || strchr(".+_-", *c);
    if (list) CFRelease(list);
    if (data) CFRelease(data);
    free(bytes);
    return ok ? version : NULL;
}

// platform: V8 takes one dash or two
static int hasJitless(const char *flags) {
    for (const char *at = flags; *at;) {
        at += strspn(at, " \t\n");
        size_t n = strcspn(at, " \t\n"), dashes = strspn(at, "-");
        if ((dashes == 1 || dashes == 2) && n - dashes == strlen("jitless") && !strncmp(at + dashes, "jitless", n - dashes)) return 1;
        at += n;
    }
    return 0;
}

// spec: grammar amendment 5, part D -- a word on the app's command line is never applied as a switch, so one that weakens
//       does no harm. Whoever gives one of these expects protection, and would silently not get it. The rest are the app's
// platform: Chromium takes "-" and "--", and no switch after a bare "--" (read, base/command_line.cc at 83.0.4103.122)
const char *EHSwitchThatMatters(int argc, char **argv) {
    static const char *const names[] = {"disable-geolocation", "host-resolver-rules", "host-rules", "isolate-origins",
        "proxy-pac-url", "proxy-server", "site-per-process", "ssl-version-min"};
    for (int i = 1; i < argc && strcmp(argv[i], "--"); i++) {
        const char *name = argv[i] + (argv[i][0] == '-') + (argv[i][0] == '-' && argv[i][1] == '-');
        size_t n = strcspn(name, "=");
        if (name == argv[i]) continue;
        for (size_t k = 0; k < sizeof names / sizeof *names; k++)
            if (strlen(names[k]) == n && !strncmp(name, names[k], n)) return names[k];
        if (n == strlen("js-flags") && !strncmp(name, "js-flags=", n + 1) && hasJitless(name + n + 1)) return "js-flags=--jitless";
    }
    return NULL;
}

static int sameFile(const char *a, const char *b) {
    struct stat one, other;
    return !stat(a, &one) && !stat(b, &other) && one.st_dev == other.st_dev && one.st_ino == other.st_ino;
}

typedef int (*CoreMain)(int argc, char **argv, char **envp, EHAppState *app);

static CoreMain openCore(char *why, size_t size) {
    char path[PATH_MAX];
    Dl_info from;
    struct stat s;
    const char *slash = dladdr((const void *)recaulk_electron_main, &from) ? strrchr(from.dli_fname, '/') : NULL;
    int n = slash ? snprintf(path, sizeof path, "%.*s/%s", (int)(slash - from.dli_fname), from.dli_fname, EHCoreFile) : -1;
    if (n < 0 || (size_t)n >= sizeof path) return EHRefused(why, size, "its path can't be told"), NULL;
    // platform: dlopen of a FIFO waits for a writer
    if (!stat(path, &s) && !S_ISREG(s.st_mode)) return EHRefused(why, size, "%s is not a file", path), NULL;
    void *image = dlopen(path, RTLD_NOW | RTLD_LOCAL), *entry = image ? dlsym(image, EHCoreEntry) : NULL;
    if (!entry) return EHRefused(why, size, "%s", dlerror()), NULL;
    // platform: 10.9's dyld tries DYLD_LIBRARY_PATH/core.dylib before the path it was given
    if (!dladdr(entry, &from) || !sameFile(from.dli_fname, path)) return EHRefused(why, size, "%s is not defined in %s", EHCoreEntry, path), NULL;
    return (CoreMain)entry;
}

// Of the app that EHReceiptOpenFor found the receipt in.
// platform: started through a link to the executable, 10.9's main bundle has no identifier (measured, run.py)
static const char *bundleId(const char *executable, char id[256]) {
    char path[PATH_MAX];
    if (!realpath(executable, path)) return NULL;
    for (int i = 0; i < 3; i++) *strrchr(path, '/') = 0;    // the receipt was in Contents/Resources, so all three are there
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), true);
    CFBundleRef bundle = url ? CFBundleCreate(NULL, url) : NULL;
    CFStringRef is = bundle ? CFBundleGetIdentifier(bundle) : NULL;
    int ok = is && CFStringGetCString(is, id, 256, kCFStringEncodingUTF8);
    if (bundle) CFRelease(bundle);
    if (url) CFRelease(url);
    return ok ? id : NULL;
}

__attribute__((visibility("default"))) int recaulk_electron_main(int argc, char **argv, char **envp) {
    char why[1024], executable[PATH_MAX], id[256], text[65];
    uint32_t room = sizeof executable;
    openStandardFiles();
    // spec: electron/launcher/README.md "Asked to run as Node" -- Electron's own test
    const char *variable = getenv("ELECTRON_RUN_AS_NODE");
    int asNode = variable && *variable;
    if (_NSGetExecutablePath(executable, &room)) return EHRefuse("the app", "the path of its executable is too long", !asNode);

    EHReceipt *receipt = EHReceiptOpenFor(executable, EHContentBuiltIn(), why, sizeof why);
    if (!receipt) return EHRefuse("the app's receipt", why, !asNode);
    // Not run as an app instead: whoever set the variable wants no window. Stage 4 runs Node here
    if (asNode && !EHHas(EHReceiptApp(receipt, "fuses").value, "run_as_node=off"))
        return EHRefuse("ELECTRON_RUN_AS_NODE", "this runtime can't run an app as Node yet", 0);
    EHAppState *app = EHAppStateMake(EHContentBuiltIn(), receipt);
    if (!app) return EHRefuse("the app's receipt", "no memory", 1);

    const char *given = EHSwitchThatMatters(argc, argv);
    if (given) {
        snprintf(why, sizeof why, "--%s has no effect here, so the app doesn't start without what it asks for", given);
        return EHRefuse("the command line", why, 1);
    }

    // The receipt has no floor of its own yet: EHReceipt.c refuses the field until it takes the whole schema
    const char *floor = EHJSONString(EHJSONMember(EHJSONMember(EHProvisional("requirements.json"), "webkit"), "floor"));
    const char *webkit = EHWebKitVersionOf(WEBKIT_PLIST, text);
    if (recaulk_webkit_order(webkit, floor) < RECAULK_WEBKIT_SAME) {
        EHRun run = {.bundleId = bundleId(executable, id), .receipt = EHReceiptDigest(receipt), .build = EH_BUILD, .webkit = webkit, .mip = -1};
        EHObserveEvent(&run, &(EHEvent){.kind = "requirement-refused", .requirement = "webkit"});
        if (webkit) snprintf(why, sizeof why, "version %s is installed, and %s or later is needed", webkit, floor ? floor : "an unknown one");
        else snprintf(why, sizeof why, "its version can't be read, and %s or later is needed", floor ? floor : "an unknown one");
        return EHRefuse("WebKit", why, 1);
    }

    CoreMain core = openCore(why, sizeof why);
    return core ? core(argc, argv, envp, app) : EHRefuse("Recaulk's Electron runtime", why, 1);
}
