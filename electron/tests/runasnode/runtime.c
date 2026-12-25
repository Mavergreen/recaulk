// platform: macOS-only -- dyld
// Stands in for stage 2's loader. The file "settings" beside it replaces the receipt, one a line: the node24 prefix; the
// fuses; 0 to start without the snapshot; the Electron and the Chrome version; the resources, from the bundle's Contents.
// "-" leaves one of the last three out
#include "../../runtime/node/EHRunAsNode.h"

#include <dlfcn.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int refuse(const char *why) {
    fprintf(stderr, "runtime: %s\n", why);
    return 70;
}

// The resources of the running app, NAME.app/Contents/MacOS/PROGRAM.
static const char *resources_of(const char *name, char path[PATH_MAX + 64]) {
    uint32_t size = PATH_MAX;
    if (_NSGetExecutablePath(path, &size) != 0) return NULL;
    *strrchr(path, '/') = '\0';
    strcpy(strrchr(path, '/') + 1, name);
    return path;
}

static const char *given(const char *s) { return strcmp(s, "-") == 0 ? NULL : s; }

__attribute__((visibility("default"))) int recaulk_electron_main(int argc, char **argv, char **envp);
int recaulk_electron_main(int argc, char **argv, char **envp) {
    const char *asked = getenv("ELECTRON_RUN_AS_NODE");
    char path[PATH_MAX + 64], prefix[PATH_MAX], why[4096], *leaf;
    char electron[64], chrome[64], name[64], resources[PATH_MAX + 64];
    int (*run)(int, char **, const EHNodeFacts *, const EHRunAsNodeSettings *) = NULL;
    EHRunAsNodeSettings app = {0, NULL, NULL, NULL};
    unsigned snapshot;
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
    read = fscanf(settings, "%1023[^\n]\n%u\n%u\n%63s\n%63s\n%63s", prefix, &app.fuses, &snapshot, electron, chrome,
                  name);
    fclose(settings);
    if (read != 6) return refuse("bad settings");
    if (EHNodeFactsRead(prefix, &facts, why, sizeof why) != 0) return refuse(why);
    app.electron = given(electron);
    app.chrome = given(chrome);
    if (given(name)) app.resources = resources_of(name, resources);
    if (!snapshot) facts.snapshot[0] = '\0';
    strcpy(leaf, "runasnode.137.dylib");
    library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (library) *(void **)&run = dlsym(library, "recaulk_run_as_node");
    return run ? run(argc, argv, &facts, &app) : refuse(dlerror());
}
