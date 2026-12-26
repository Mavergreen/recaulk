// platform: macOS-only -- dyld
// spec: .superpowers/plans/2026-12-25-electron-stage4.md § 2 "Startup order" -- stands in for the runtime's loader:
//       runasnode/launcher.c calls it for a converted app. It gives closed standard descriptors to /dev/null, then runs
//       plain Node if ELECTRON_RUN_AS_NODE asks for it, and otherwise the app, which is probe.dylib. NODE_PROBE_PREFIX is
//       another node24, for a test that has not installed one.
#include "../../runtime/node/EHRunAsNode.h"

#include <dlfcn.h>
#include <fcntl.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum { FUSES = EHFuseNodeOptions | EHFuseInspect | EHFuseRunAsNode };

static int refuse(const char *why) {
    fprintf(stderr, "node-probes loader: %s\n", why);
    return 70;
}

__attribute__((visibility("default"))) int recaulk_electron_main(int argc, char **argv, char **envp);
int recaulk_electron_main(int argc, char **argv, char **envp) {
    const char *asked = getenv("ELECTRON_RUN_AS_NODE"), *prefix = getenv("NODE_PROBE_PREFIX");
    char path[PATH_MAX + 64], resources[PATH_MAX + 64], why[4096], *leaf, *error = NULL;
    static EHNodeFacts facts;
    static EHNodeKept kept;
    uint32_t size = PATH_MAX;
    Dl_info self;
    void *library;
    int fd;
    (void)envp;
    // The lowest free number is the one that open gives
    do fd = open("/dev/null", O_RDWR); while (fd >= 0 && fd <= 2);
    if (fd > 2) close(fd);
    if (!dladdr((void *)recaulk_electron_main, &self) || !realpath(self.dli_fname, path)) return refuse("where am I?");
    leaf = strrchr(path, '/') + 1;
    if (EHNodeFactsRead(prefix ? prefix : "/usr/local/mavergreen/node24", &facts, why, sizeof why) != 0) return refuse(why);
    if (asked && *asked) {
        int (*run)(int, char **, const EHNodeFacts *, const EHRunAsNodeSettings *) = NULL;
        EHRunAsNodeSettings app = {FUSES, "44.12.2", NULL, resources};
        if (_NSGetExecutablePath(resources, &size) != 0) return refuse("which app is this?");
        *strrchr(resources, '/') = '\0';
        strcpy(strrchr(resources, '/') + 1, "Resources");
        strcpy(leaf, "runasnode.137.dylib");
        library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
        if (library) *(void **)&run = dlsym(library, "recaulk_run_as_node");
        return run ? run(argc, argv, &facts, &app) : refuse(dlerror());
    } else {
        int (*run)(int, char **, const EHNodeFacts *, const EHNodeKept *, const char *) = NULL;
        if (EHNodeFilterEnvironment(EHNodeFilterApp, FUSES, &kept, &error) != 0) return refuse(error);
        strcpy(leaf, "probe.dylib");
        library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
        if (library) *(void **)&run = dlsym(library, "probe_main");
        if (!run) return refuse(dlerror());
        leaf[-1] = '\0';
        return run(argc, argv, &facts, &kept, path);
    }
}
