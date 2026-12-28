// spec: electron/runtime/loader/loader.h -- a stand-in for core.dylib: it says that it ran, and what it was given
#include "loader.h"

#include <CoreFoundation/CoreFoundation.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#ifndef ENTRY
#define ENTRY EHCoreMain
#endif

int ENTRY(int argc, char **argv, char **envp, const EHStart *start) {
    char id[256] = "none";
    CFStringRef is = CFBundleGetIdentifier(CFBundleGetMainBundle());
    if (is) CFStringGetCString(is, id, sizeof id, kCFStringEncodingUTF8);
    // a core refuses by itself after the loader has handed over, and then the launch isn't through
    if (getenv("LOADER_TEST_LATE")) return 78;
    EHAppState *app = start->launched(1);
    int next = open("/dev/null", O_RDONLY);
    FILE *f = fopen(getenv("LOADER_TEST_MARKER"), "a");
    if (!f) return 3;
    fprintf(f, "app=%d envp=%d id=%s next=%d", app && start->launched(0) == app, envp && *envp, id, next > 2);
    fprintf(f, " given=%s", start->run.bundleId);
    fprintf(f, " node=%s/%lld", start->run.node, (long long)start->run.modules);
    fprintf(f, " facts=%s resources=%s", start->node->release, start->resources);
    for (int i = 1; i < argc; i++) fprintf(f, " %s", argv[i]);
    fprintf(f, "\n");
    fclose(f);
    return 41;
}
