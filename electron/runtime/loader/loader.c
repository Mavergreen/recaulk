#include "loader.h"
#include "EHRefusal.h"
#include "webkit_order.h"

#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/utsname.h>
#include <unistd.h>

// spec: tests/electron/loader.sh -- only a test build has these settings, and the shipped one must not have their names
#ifdef EH_LOADER_TEST
#include "loader-test-settings.h"
#else
#define WEBKIT_PLIST EHWebKitPlist
#define SYSTEM_PLIST EHSystemPlist
#define NODE_PREFIXES EHNodePrefixes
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

// NULL: it can't be read, or isn't a version by its characters.
static const char *versionOf(const char *plist, CFStringRef key, char version[65]) {
    size_t length = 0;
    char *bytes = EHReadFile(plist, 1 << 20, &length, NULL, 0);
    CFDataRef data = bytes ? CFDataCreate(NULL, (const UInt8 *)bytes, (CFIndex)length) : NULL;
    CFPropertyListRef list = data ? CFPropertyListCreateWithData(NULL, data, kCFPropertyListImmutable, NULL, NULL) : NULL;
    CFTypeRef value = list && CFGetTypeID(list) == CFDictionaryGetTypeID() ? CFDictionaryGetValue(list, key) : NULL;
    int ok = value && CFGetTypeID(value) == CFStringGetTypeID() && CFStringGetCString(value, version, 65, kCFStringEncodingASCII) && *version;
    // spec: observation-schema.json, version-text
    ok = ok && *version >= '0' && *version <= '9';
    for (const char *c = version; ok && *c; c++)
        ok = (*c >= '0' && *c <= '9') || (*c >= 'A' && *c <= 'Z') || (*c >= 'a' && *c <= 'z') || strchr(".+_-", *c);
    if (list) CFRelease(list);
    if (data) CFRelease(data);
    free(bytes);
    return ok ? version : NULL;
}

const char *EHWebKitVersionOf(const char *plist, char version[65]) { return versionOf(plist, CFSTR("CFBundleVersion"), version); }

// Whether the N characters at TEXT are NAME. As V8 compares its flags, "_" is "-".
static int isFlag(const char *text, size_t n, const char *name) {
    size_t i = 0;
    while (i < n && name[i] && (text[i] == '_' ? '-' : text[i]) == name[i]) i++;
    return i == n && !name[i];
}

// platform: V8 takes one dash or two, and "no" with or without a dash after it (read, src/flags/flags.cc at 12.0.267.17).
//           All are in src/flags/flag-definitions.h at 8.3.110.13, 12.0.267.17 or e51a6bf0, those of Electron 9, 28 and 44
//           A flag counts whatever its value, and even if a later one undoes it: --jitless=false refuses too
static const char *restrictingFlag(const char *flags) {
    static const char *const restrict_[] = {"disallow-code-generation-from-strings", "jitless", "lite-mode", "regexp-interpret-all",
        "untrusted-code-mitigations", "wasm-jitless", "wasm-write-protect-code-memory", "write-protect-code-memory"};
    static const char between[] = " \t\r\n,\"'";
    for (const char *at = flags; *at;) {
        at += strspn(at, between);
        const char *name = at + (at[0] == '-') + (at[0] == '-' && at[1] == '-');
        size_t n = strcspn(name, " \t\r\n,\"'=");
        if (name != at) {
            for (size_t i = 0; i < sizeof restrict_ / sizeof *restrict_; i++) if (isFlag(name, n, restrict_[i])) return restrict_[i];
            if (n > 2 && !strncmp(name, "no", 2)) {
                size_t skip = name[2] == '-' || name[2] == '_' ? 3 : 2;
                if (isFlag(name + skip, n - skip, "expose-wasm")) return "no-expose-wasm";
            }
        }
        at += strcspn(at, between);
    }
    return NULL;
}

// spec: 2026-12-25, the maintainer -- a protective switch that this runtime can't honour stops the launch with a message.
//       A word on the app's command line is never applied as a switch (grammar amendment 5, part D), so one that weakens or
//       opens something does no harm and is only counted. One that may do either is here
// platform: read in Chromium at 83.0.4103.122, 120.0.6099.291 and 152.0.7977.169, and in Electron at 9.4.4 to 44.12.2.
//           What each does there is by those files' own words, not measured
static const char *const Refused[] = {
    // chrome/common/chrome_switches.cc, components/network_session_configurator/common/network_switch_list.h and
    // services/network/public/cpp/network_switches.cc: where requests go, and by what
    "disable-http2", "disable-quic", "host-resolver-rules", "host-rules", "ip-address-space-overrides", "no-pings", "no-proxy-server",
    "proxy-auto-detect", "proxy-bypass-list", "proxy-pac-url", "proxy-server", "testing-fixed-http-port", "testing-fixed-https-port",
    // chrome_switches.cc: TLS and credentials. Electron's shell/common/options_switches has auth-server-whitelist
    "auth-server-allowlist", "auth-server-whitelist", "cipher-suite-blacklist", "ssl-version-min",
    // content/public/common/content_switches.cc and chrome_switches.cc: WebRTC's addresses and headers
    "enable-webrtc-srtp-encrypted-headers", "enforce-webrtc-ip-permission-check", "force-webrtc-ip-handling-policy", "webrtc-ip-handling-policy",
    // content_switches.cc, sandbox/policy/switches.cc and Electron's options_switches: processes, the sandbox, strictness
    "enable-potentially-annoying-security-features", "enable-sandbox", "enable-strict-mixed-content-checking",
    "enable-strict-powerful-feature-restrictions", "gpu-sandbox-failures-fatal", "isolate-origins", "isolation-by-default",
    "site-per-process",
    // content_switches.cc: what a page's script has. disable-geolocation is in Electron's docs/api/command-line-switches.md
    "disable-3d-apis", "disable-blink-features", "disable-databases", "disable-file-system", "disable-geolocation",
    "disable-javascript-harmony-shipping", "disable-local-storage", "disable-media-session-api", "disable-notifications",
    "disable-origin-trial-controlled-blink-features", "disable-permissions-api", "disable-presentation-api",
    "disable-reading-from-canvas", "disable-remote-fonts", "disable-remote-playback-api", "disable-scroll-to-text-fragment",
    "disable-shared-workers", "disable-speech-api", "disable-speech-synthesis-api", "disable-webgl", "disable-webgl2",
    // Electron's shell/app/electron_main_delegate.cc: data that was meant to be separate would go into the app's own store.
    // Nothing in Electron reads incognito and guest, which are Chrome's
    "user-data-dir"};

// spec: observation-schema.json, rule switches -- what isn't counted. Nor are -NS and -Apple, which are Cocoa's own settings
// platform: Chromium trims each argument, takes "-" and "--", and no switch after a bare "--" (read, base/command_line.cc at
//           83.0.4103.122, 120.0.6099.291 and 152.0.7977.169). The Finder gives -psn_
int EHSwitchesThatMatter(int argc, char **argv, char name[64], int *others) {
    int matter = 0;
    *others = 0;
    for (int i = 1; i < argc; i++) {
        static const char blank[] = " \t\n\v\f\r";
        const char *arg = argv[i] + strspn(argv[i], blank), *word = arg + (arg[0] == '-') + (arg[0] == '-' && arg[1] == '-');
        size_t length = strlen(word), n;
        while (length && strchr(blank, word[length - 1])) length--;
        if (!length && word - arg == 2) break;
        if (!length || word == arg) continue;
        n = strcspn(word, "=");
        if (n > length) n = length;
        const char *is = NULL;
        for (size_t k = 0; k < sizeof Refused / sizeof *Refused; k++)
            if (strlen(Refused[k]) == n && !strncmp(word, Refused[k], n)) is = Refused[k];
        const char *flag = n == strlen("js-flags") && !strncmp(word, "js-flags=", n + 1) ? restrictingFlag(word + n + 1) : NULL;
        int system = !strncmp(arg, "-psn_", 5) || !strncmp(arg, "-NS", 3) || !strncmp(arg, "-Apple", 6);
        if (!is && !flag) *others += !system;
        else if (!matter++) snprintf(name, 64, "%s%s", flag ? "js-flags=--" : "", flag ? flag : is);
    }
    return matter;
}

static int sameFile(const char *a, const char *b) {
    struct stat one, other;
    return !stat(a, &one) && !stat(b, &other) && one.st_dev == other.st_dev && one.st_ino == other.st_ino;
}

typedef int (*CoreMain)(int argc, char **argv, char **envp, const EHStart *start);

// Copies what follows LABEL on its line of TEXT.
static int lineAfter(const char *text, const char *label, char out[PATH_MAX]) {
    const char *at = strstr(text, label);
    int n = at ? (int)strcspn(at + strlen(label), "\n") : 0;
    return n && snprintf(out, PATH_MAX, "%.*s", n, at + strlen(label)) < PATH_MAX;
}

// spec: requirements-schema.json, rule bound -- whether SAID, dlopen's error for the core, is about a Node. Then WHY names the
//       release of the chosen one, whose facts are FACTS, or the path of another that dyld came to.
// platform: dyld says "Symbol not found: ", "Referenced from: " and "Expected in: ", or "Library not loaded: " and the second,
//           each on a line (measured on 10.9.5, with libraries made for it)
static int isNodesFault(const char *said, const EHNodeFacts *facts, char *why, size_t size) {
    char symbol[PATH_MAX], from[PATH_MAX], in[PATH_MAX], real[PATH_MAX], node[PATH_MAX];
    int misses = lineAfter(said, "Symbol not found: ", symbol) && lineAfter(said, "Expected in: ", in) && EHIsLibnode(in);
    const char *libnode = misses ? in : lineAfter(said, "Referenced from: ", from) && EHIsLibnode(from) ? from
                        : lineAfter(said, "Library not loaded: ", in) && EHIsLibnode(in) ? in : NULL;
    if (!libnode) return 0;
    if (libnode[0] == '/' && !(realpath(libnode, real) && !strcmp(real, facts->libnode))) snprintf(node, sizeof node, "%s", libnode);
    else snprintf(node, sizeof node, "node%.*s %s", (int)strcspn(facts->version, "."), facts->version, facts->release);
    if (misses) return !EHRefused(why, size, "%s doesn't have %s, which this runtime needs", node, symbol);
    const char *what = strstr(said, "): ");         // after "dlopen(PATH, MODE"
    return !EHRefused(why, size, "%s can't be loaded: %s", node, what ? what + 3 : said);
}

// NODE is whether the core didn't open because of the Node that it is bound to.
static CoreMain openCore(const EHNodeFacts *facts, int *node, char *why, size_t size) {
    char path[PATH_MAX];
    Dl_info from;
    struct stat s;
    *node = 0;
    const char *slash = dladdr((const void *)recaulk_electron_main, &from) ? strrchr(from.dli_fname, '/') : NULL;
    int n = slash ? snprintf(path, sizeof path, "%.*s/%s", (int)(slash - from.dli_fname), from.dli_fname, EHCoreFile) : -1;
    if (n < 0 || (size_t)n >= sizeof path) return EHRefused(why, size, "its path can't be told"), NULL;
    // platform: dlopen of a FIFO waits for a writer
    if (stat(path, &s)) return EHRefused(why, size, "there is no %s: %s", path, strerror(errno)), NULL;
    if (!S_ISREG(s.st_mode)) return EHRefused(why, size, "%s is not a file", path), NULL;
    void *image = dlopen(path, RTLD_NOW | RTLD_LOCAL), *entry = image ? dlsym(image, EHCoreEntry) : NULL;
    if (!entry) {
        const char *said = dlerror();
        if (!said) said = "dlopen gives no reason";
        *node = !image && isNodesFault(said, facts, why, size);
        if (!*node) EHRefused(why, size, "%s", said);
        return NULL;
    }
    // platform: 10.9's dyld tries DYLD_LIBRARY_PATH/core.dylib before the path it was given
    if (!dladdr(entry, &from) || !sameFile(from.dli_fname, path)) return EHRefused(why, size, "%s is not defined in %s", EHCoreEntry, path), NULL;
    return (CoreMain)entry;
}

// Of the app that EHReceiptOpenFor found the receipt in, whose Resources go to RESOURCES. ID is empty if there is none.
// platform: started through a link to the executable, 10.9's main bundle has no identifier (measured, run.py)
// Check the converted bundle itself, including when the launcher was reached through a link.
static void readBundle(const char *executable, char resources[PATH_MAX], char id[1024], int *blocksMixedContent) {
    *blocksMixedContent = 0;
    char path[PATH_MAX];
    id[0] = resources[0] = 0;
    if (!realpath(executable, path)) return;
    for (int i = 0; i < 2; i++) *strrchr(path, '/') = 0;    // the receipt was in Contents/Resources, so all three are there
    if (snprintf(resources, PATH_MAX, "%s/Resources", path) >= PATH_MAX) return;
    *strrchr(path, '/') = 0;
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), true);
    CFBundleRef bundle = url ? CFBundleCreate(NULL, url) : NULL;
    CFStringRef is = bundle ? CFBundleGetIdentifier(bundle) : NULL;
    if (is && (CFGetTypeID(is) != CFStringGetTypeID() || !CFStringGetCString(is, id, 1024, kCFStringEncodingUTF8))) strcpy(id, "?");
    CFDictionaryRef info = bundle ? CFBundleGetInfoDictionary(bundle) : NULL;
    CFTypeRef behaviors = info ? CFDictionaryGetValue(info, CFSTR("AquaWebKitSDKAlignedBehaviors")) : NULL;
    if (behaviors && CFGetTypeID(behaviors) == CFDictionaryGetTypeID())
        *blocksMixedContent = CFDictionaryGetValue(behaviors, CFSTR("BlockOrUpgradeMixedContent")) == kCFBooleanTrue;
    if (bundle) CFRelease(bundle);
    if (url) CFRelease(url);
}

// spec: Electron's build/fuses/build.py, 19.1.9 to 44.12.2 -- a fuse is on only if its byte is '1', so one that is removed
//       is off. Before 12.0.0 there is none, and the variable always counts
static int runsAsNode(const EHReceipt *receipt) {
    const EHJSON *fuses = EHReceiptApp(receipt, "fuses").value;
    return !EHHas(fuses, "run_as_node=off") && !EHHas(fuses, "run_as_node=removed");
}

// Every Node that the content lists and that is there, for as long as the process runs. NULL: no memory.
static EHNodeInstalled *installedNodes(EHInstalled **installed, size_t *count) {
    const EHJSON *items = EHJSONMember(EHContentRequirements(EHContentBuiltIn()), "node");
    size_t most = EHJSONCount(items) + 1;
    EHNodeInstalled *read = calloc(most, sizeof *read);
    *installed = calloc(most, sizeof **installed);
    *count = 0;
    if (!read || !*installed) return NULL;
    for (const EHJSON *i = EHJSONFirst(items); i; i = EHJSONNext(i)) {
        const char *floor = EHJSONString(EHJSONMember(i, "floor"));
        char prefix[PATH_MAX];
        struct stat s;
        int n = snprintf(prefix, sizeof prefix, "%s/node%.*s", NODE_PREFIXES, (int)strcspn(floor, "."), floor);
        if (n < 0 || (size_t)n >= sizeof prefix || (stat(prefix, &s) && errno == ENOENT)) continue;
        EHNodeInstalled *node = &read[*count];
        // one that isn't whole has no PRODUCT, which refuses it
        int whole = EHNodeInstalledRead(prefix, node, NULL, 0);
        (*installed)[(*count)++] = (EHInstalled){.major = atoi(floor), .embedding = node->embedding, .length = node->length,
            .product = whole ? node->product : NULL, .version = whole ? node->version : NULL};
    }
    return read;
}

// A launch, as far as it has come
typedef struct {
    EHRun run;
    int dialog;
    const char *why;        // the reason of the rule that was asked last
} Launch;

// WHY without the id of the rule that it starts with
static int refuseLaunch(const Launch *l, const char *subject) {
    const char *text = strstr(l->why, ": ");
    return EHRefuse(subject, text ? text + 2 : l->why, l->dialog);
}

static int refuseFor(const Launch *l, const char *requirement, const char *subject, int hasRule) {
    EHObserveEvent(&l->run, &(EHEvent){.kind = "requirement-refused", .requirement = requirement});
    return hasRule ? refuseLaunch(l, subject) : EHRefuse(subject, l->why, l->dialog);
}

static void noteWithdrawn(const EHRun *run, const EHJSON *names, int refused) {
    for (const EHJSON *i = EHJSONFirst(names); i; i = EHJSONNext(i))
        EHObserveEvent(run, &(EHEvent){.kind = "adaptation-withdrawn", .entry = EHJSONString(i), .refused = refused});
}

static void noteWorse(const EHRun *run, const EHJSON *worse, int refused) {
    for (const EHJSON *i = EHJSONFirst(worse); i; i = EHJSONNext(i))
        EHObserveEvent(run, &(EHEvent){.kind = "status-worse", .entry = EHJSONString(EHJSONMember(i, "entry")), .refused = refused,
            .before = EHJSONString(EHJSONMember(i, "before")), .now = EHJSONString(EHJSONMember(i, "now"))});
}

// What a launch leaves for the core to say, once the core lets the app go on
static struct {
    int done;
    EHRun run;
    EHAppState *app;
    EHJSON *withdrawn, *worse;
    int others, differs;
    char cxxRelease[64];
} through;

static EHAppState *launched(int snapshot) {
    if (through.done++) return through.app;
    EHObserveEvent(&through.run, &(EHEvent){.kind = "launched", .mode = "app", .cxx_runtime = through.cxxRelease, .snapshot = snapshot,
                                            .node_major_differs = through.differs});
    noteWithdrawn(&through.run, through.withdrawn, 0);
    noteWorse(&through.run, through.worse, 0);
    if (through.others) EHObserveEvent(&through.run, &(EHEvent){.kind = "launch-switches", .count = through.others});
    return through.app;
}

__attribute__((visibility("default"))) int recaulk_electron_main(int argc, char **argv, char **envp) {
    const EHContent *content = EHContentBuiltIn();
    // spec: EHLaunch.h, EHLaunchChosen -- 700 bytes for each Node of the content, and 200 more
    const size_t size = 1200 + (content ? 700 * EHJSONCount(EHJSONMember(EHContentRequirements(content), "node")) : 0);
    char *why = malloc(size), executable[PATH_MAX], text[65], system[65], given[64];
    static char id[1024], resources[PATH_MAX], cxxProduct[64];     // the core has the first two
    uint32_t room = sizeof executable;
    openStandardFiles();
    // spec: electron/launcher/README.md "Asked to run as Node" -- Electron's own test
    const char *variable = getenv("ELECTRON_RUN_AS_NODE");
    int asNode = variable && *variable;
    if (!why) return EHRefuse("the app", "no memory", !asNode);
    if (_NSGetExecutablePath(executable, &room)) return EHRefuse("the app", "the path of its executable is too long", !asNode);

    EHReceipt *receipt = EHReceiptOpenFor(executable, content, why, size);
    if (!receipt) return EHRefuse("the app's receipt", why, !asNode);
    asNode = asNode && runsAsNode(receipt);

    int blocksMixedContent;
    readBundle(executable, resources, id, &blocksMixedContent);
    if (!EHIsBundleId(id)) {
        if (*id) EHRefused(why, size, "%.80s is not one that this runtime takes", id);
        else EHRefused(why, size, "the app has none");
        return EHRefuse("CFBundleIdentifier", why, !asNode);
    }
    if (!blocksMixedContent)
        return EHRefuse("AquaWebKitSDKAlignedBehaviors.BlockOrUpgradeMixedContent", "expected Boolean true in Info.plist", !asNode);
    through.app = EHAppStateMake(content, receipt);
    if (!through.app) return EHRefuse("the app's receipt", "no memory", !asNode);

    // spec: EHLaunch.h -- every check of a launch. A run as Node has no switches and no windows, and has every other one
    const char *webkit = EHWebKitVersionOf(WEBKIT_PLIST, text);
    Launch l = {.run = {.bundleId = id, .receipt = EHReceiptDigest(receipt), .build = EH_BUILD, .webkit = webkit, .mip = -1},
                .dialog = !asNode, .why = why};
    int matter = asNode ? 0 : EHSwitchesThatMatter(argc, argv, given, &through.others);
    if (matter) {
        EHObserveEvent(&l.run, &(EHEvent){.kind = "launch-switches", .count = matter, .refused = 1});
        EHRefused(why, size, "--%s has no effect here, so the app doesn't start without what it asks for", given);
        return EHRefuse("the command line", why, 1);
    }

    // spec: receipt-schema.json, rule webkit -- the later of the app's and the runtime's own
    const char *floor = EHJSONString(EHJSONMember(EHJSONMember(EHContentRequirements(content), "webkit"), "floor"));
    if (recaulk_webkit_order(EHReceiptWebKit(receipt), floor) > RECAULK_WEBKIT_SAME) floor = EHReceiptWebKit(receipt);
    if (recaulk_webkit_order(webkit, floor) < RECAULK_WEBKIT_SAME) {
        if (webkit) EHRefused(why, size, "version %s is installed, and %s or later is needed: install the latest Aqua WebKit", webkit, floor ? floor : "an unknown one");
        else EHRefused(why, size, "its version can't be read, and %s or later is needed: install the latest Aqua WebKit", floor ? floor : "an unknown one");
        return refuseFor(&l, "webkit", "WebKit", 0);
    }

    size_t count;
    EHInstalled *installed;
    const EHInstalled *chosen;
    const char *lacks;
    const EHNodeInstalled *read = installedNodes(&installed, &count);
    if (!read) return EHRefuse("the app", "no memory", l.dialog);
    if (!EHLaunchChosen(content, receipt, installed, count, &chosen, &lacks, why, size))
        return refuseFor(&l, lacks, "Node", 1);
    const EHNodeFacts *node = &read[chosen - installed].facts;
    if (!EHLaunchNode(receipt, node->version, &through.differs, why, size)) return refuseFor(&l, "node", "Node", 1);
    if (!EHLaunchAddons(receipt, node->napi, node->modules, chosen->product, chosen->version, &lacks, why, size))
        return refuseFor(&l, lacks, "the app's addons", 1);

    struct utsname kernel;
    EHMeasured real = {.node = node->version, .osRelease = uname(&kernel) ? NULL : kernel.release,
                       .systemVersion = versionOf(SYSTEM_PLIST, CFSTR("ProductVersion"), system)};
    if (!EHLaunchPresented(content, receipt, &real, why, size)) return refuseFor(&l, "environment", "the app", 1);
    if (!EHLaunchWithdrawn(content, receipt, &through.withdrawn, why, size)) return noteWithdrawn(&l.run, through.withdrawn, 1), refuseLaunch(&l, "the app");
    if (!EHLaunchStatuses(content, receipt, &through.worse, why, size)) return noteWorse(&l.run, through.worse, 1), refuseLaunch(&l, "the app");
    const char *kind;
    EHJSON *preferences;
    if (!asNode && !EHAcceptConfigurations(content, receipt, &kind, &preferences, why, size)) {
        // without memory for the list there is no line: an empty one would say that there was no such preference
        if (kind && preferences)
            EHObserveEvent(&l.run, &(EHEvent){.kind = "configuration-refused", .creation = kind, .reason = "no-class", .preferences = preferences});
        size_t used = strlen(why);
        if (kind) snprintf(why + used, size - used, ": a new conversion is needed");
        return refuseLaunch(&l, "the app");
    }

    int isNodes;
    CoreMain core = openCore(node, &isNodes, why, size);
    if (isNodes) return refuseFor(&l, "node", "Node", 0);
    if (!core) return EHRefuse("Recaulk's Electron runtime", why, l.dialog);
    EHNodeLoad loaded = EHNodeLoadedCheck(node, cxxProduct, through.cxxRelease, why, size);
    if (loaded == EHNodeNotLoaded) return refuseFor(&l, "node", "Node", 0);
    if (loaded == EHNodeCxxWrong) return refuseFor(&l, "cxx-runtime", "the C++ runtime", 0);
    if (!EHLaunchAddons(receipt, node->napi, node->modules, cxxProduct, through.cxxRelease, &lacks, why, size))
        return refuseFor(&l, lacks, "the app's addons", 1);
    l.run.node = node->version;
    l.run.modules = node->modules;

    // Not run as an app instead: whoever set the variable wants no window. Stage 4 runs Node here
    if (asNode) return EHRefuse("ELECTRON_RUN_AS_NODE", "this runtime can't run an app as Node yet", 0);
    through.run = l.run;
    return core(argc, argv, envp, &(EHStart){.receipt = receipt, .run = l.run, .resources = resources, .node = node, .launched = launched});
}
