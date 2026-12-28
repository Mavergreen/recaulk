// spec: electron/runtime/loader/EHNodeFacts.h -- prints what each function answers, for tests/electron/node-facts.sh
#include "EHNodeFacts.h"

#include <stdio.h>
#include <string.h>

static int read_facts(const char *prefix) {
    EHNodeFacts f;
    char why[4096] = "";
    if (EHNodeFactsRead(prefix, &f, why, sizeof why) != 0) {
        printf("refused: %s\n", why);
        return 1;
    }
    printf("prefix=%s\nrelease=%s\nlibnode=%s\nsnapshot=%s\ncxx_product=%s\ncxx_min=%s\nmodules=%lld\n", f.prefix, f.release, f.libnode,
           f.snapshot, f.cxx_product, f.cxx_min, (long long)f.modules);
    return 0;
}

#ifdef __APPLE__
#include <dlfcn.h>

// images PREFIX LIBRARY...: opens each in turn, the core among them, and asks the core's own EHNodeImagesCheck. The core
// is the one that defines node_facts_core; it is opened as the launcher opens the loader, the others for everyone
static int check_images(const char *prefix, char **libraries) {
    int (*core)(const char *, char *, size_t) = NULL;
    char why[4096] = "";
    Dl_info owner;
    void *new_symbol;
    for (; *libraries; libraries++) {
        int is_core = strstr(*libraries, "/core") != NULL;
        void *image = dlopen(*libraries, RTLD_NOW | (is_core ? RTLD_LOCAL : RTLD_GLOBAL));
        if (!image) {
            printf("dlopen: %s\n", dlerror());
            return 2;
        }
        if (is_core) core = (int (*)(const char *, char *, size_t))dlsym(image, "node_facts_core");
    }
    // Which library a search by symbol would have named
    new_symbol = dlsym(RTLD_DEFAULT, "_Znwm");
    if (new_symbol && dladdr(new_symbol, &owner)) printf("operator new: %s\n", owner.dli_fname);
    if (!core) return 2;
    if (core(prefix, why, sizeof why) == 0) {
        printf("accepted\n");
        return 0;
    }
    printf("refused: %s\n", why);
    return 1;
}
#endif

int main(int argc, char **argv) {
    if (argc == 3 && !strcmp(argv[1], "read")) return read_facts(argv[2]);
    if (argc == 4 && !strcmp(argv[1], "at-least")) {
        printf("%d\n", EHReleaseAtLeast(argv[2], argv[3]));
        return 0;
    }
#ifdef __APPLE__
    if (argc >= 4 && !strcmp(argv[1], "images")) return check_images(argv[2], argv + 3);
#endif
    fprintf(stderr, "usage: node_facts read PREFIX | at-least HAVE WANT | images PREFIX LIBRARY...\n");
    return 2;
}
