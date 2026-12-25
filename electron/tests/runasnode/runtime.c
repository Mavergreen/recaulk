// platform: macOS-only -- dyld
// Stands in for stage 2's loader. The file "settings" beside it replaces the receipt: the node24 prefix, the fuses, and
// 0 to start without the snapshot, one a line
#include "../../runtime/node/EHRunAsNode.h"

#include <dlfcn.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int refuse(const char *why) {
    fprintf(stderr, "runtime: %s\n", why);
    return 70;
}

__attribute__((visibility("default"))) int recaulk_electron_main(int argc, char **argv, char **envp);
int recaulk_electron_main(int argc, char **argv, char **envp) {
    const char *asked = getenv("ELECTRON_RUN_AS_NODE");
    char path[PATH_MAX + 64], prefix[PATH_MAX], why[4096], *leaf;
    int (*run)(int, char **, const EHNodeFacts *, unsigned) = NULL;
    unsigned fuses, snapshot;
    EHNodeFacts facts;
    Dl_info self;
    FILE *settings;
    void *library;
    int read;
    (void)envp;
    if (!asked || !*asked) {
        puts("the app");
        return 0;
    }
    if (!dladdr((void *)recaulk_electron_main, &self) || !realpath(self.dli_fname, path)) return refuse("where am I?");
    leaf = strrchr(path, '/') + 1;
    strcpy(leaf, "settings");
    settings = fopen(path, "r");
    if (!settings) return refuse("no settings");
    read = fscanf(settings, "%1023[^\n]\n%u\n%u", prefix, &fuses, &snapshot);
    fclose(settings);
    if (read != 3) return refuse("bad settings");
    if (EHNodeFactsRead(prefix, &facts, why, sizeof why) != 0) return refuse(why);
    if (!snapshot) facts.snapshot[0] = '\0';
    strcpy(leaf, "runasnode.137.dylib");
    library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (library) *(void **)&run = dlsym(library, "recaulk_run_as_node");
    return run ? run(argc, argv, &facts, fuses) : refuse(dlerror());
}
