#ifdef __APPLE__
#include "EHAddon.h"
#include "EHDisk.h"
#include "EHImage.h"
#include "EHNames.h"
#include "EHReceiptRules.h"

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#define InBundle "Contents/Resources/"

// The file that the receipt calls NAME, a path in the bundle, whose links conversion has followed. 0: it isn't there, or what
// is there is a link to another.
static int fileOf(const char *resources, const char *name, char path[PATH_MAX]) {
    char real[PATH_MAX];
    // RESOURCES may be a link, so its ".." needn't be Contents
    const char *end = strrchr(resources, '/');
    int n = !strncmp(name, InBundle, sizeof InBundle - 1) ? snprintf(path, PATH_MAX, "%s/%s", resources, name + sizeof InBundle - 1)
          : end && !strncmp(name, "Contents/", 9) ? snprintf(path, PATH_MAX, "%.*s%s", (int)(end - resources), resources, name + 8) : -1;
    return n > 0 && n < PATH_MAX && EHBundlePath(resources, path, real, sizeof real) && EHNameSame(real, name);
}

int EHEntry(const EHReceipt *receipt, const char *resources, char payload[PATH_MAX], char main[PATH_MAX], char *why, size_t size) {
    const EHJSON *entry = EHAt(EHReceiptRoot(receipt), F(receipt, "entry"));
    const char *root = EHTextAt(entry, F(entry, "payload")), *script = EHTextAt(entry, F(entry, "main"));
    char name[PATH_MAX];
    struct stat s;
    payload[0] = main[0] = 0;
    if (!root || !script) return EHRefused(why, size, "the receipt has no entry");
    if (snprintf(name, sizeof name, InBundle "%s/%s", root, script) >= (int)sizeof name || !fileOf(resources, name, main) ||
        stat(main, &s) || !S_ISREG(s.st_mode)) {
        main[0] = 0;
        return EHRefused(why, size, "the app's main script, %s/%s, isn't there, isn't a file, or leads to another", root, script);
    }
    snprintf(payload, PATH_MAX, "%s/%s", resources, root);
    return 1;
}

// A library of the bundle that is to be loaded, the addon first, and what loads it
typedef struct Library {
    struct Library *next;
    const struct Library *by;
    EHImage image;
    struct mach_header_64 *header;
    char path[PATH_MAX], real[PATH_MAX];    // as dyld opens it, and the file
} Library;

typedef struct {
    const char *resources;
    Library *first, *last, *now;
    int refused;
    const char *requirement;    // for the observation, if REFUSED
    char *why;
    size_t size;
} Walk;

static void add(Walk *w, const char *path) {
    char real[PATH_MAX];
    // platform: dyld loads a file once, by the first path that led to it
    int is = realpath(path, real) != NULL;
    for (Library *l = w->first; is && l; l = l->next) if (!strcmp(l->real, real)) return;
    Library *l = calloc(1, sizeof *l);
    if (!l || !(l->header = EHImageRead(path, w->why, w->size))) {
        if (!l) EHRefused(w->why, w->size, "there is no memory");
        free(l);
        w->refused = 1;
        return;
    }
    snprintf(l->path, sizeof l->path, "%s", path);
    snprintf(l->real, sizeof l->real, "%s", is ? real : path);
    l->image = (EHImage){l->header, l->path};
    l->by = w->now;
    if (w->last) w->last->next = l;
    else w->first = l;
    w->last = l;
}

// spec: contentlib.py, check_addon_links
static int isCxx(const char *name) {
    const char *slash = strrchr(name, '/');
    if (slash) name = slash + 1;
    return !strncmp(name, "libc++", 6) || !strncmp(name, "libstdc++", 9);
}

// 1 ends the search for the library that dyld would load: it is PATH, or the addon is refused.
static int consider(void *context, const char *path) {
    Walk *w = context;
    char inside[PATH_MAX];
    struct stat s;
    // platform: dlopen of a FIFO waits for a writer
    if (stat(path, &s) || !S_ISREG(s.st_mode)) return 0;
    // platform: dyld goes on to the next rpath from a file that it can't load. It says no here also to a library that needs
    //           another's rpaths, so one that can be read is looked at whatever it says, and then the next one too
    int loads = EHImageHas(path) && dlopen_preflight(path);
    struct mach_header_64 *header = EHImageRead(path, NULL, 0);
    if ((header || loads) && EHBundlePath(w->resources, path, inside, sizeof inside)) add(w, path);
    free(header);
    return w->refused || loads;
}

// 1 ends the walk: refused
static int look(void *context, const char *name) {
    Walk *w = context;
    if (isCxx(name)) {
        EHRefused(w->why, w->size, "%s loads %s, and the receipt has no cxx_runtime for the addon", w->now->path, name);
        w->requirement = "cxx-runtime";
        return w->refused = 1;
    }
    // platform: dyld takes an @rpath by the rpaths of the image that asks, and then of those that led to it
    for (const Library *l = w->now; l; l = strncmp(name, "@rpath/", 7) ? NULL : l->by)
        if (EHImageEachFile(&l->image, name, consider, w)) break;
    return w->refused;      // one that isn't there is for dyld to say, if it is needed
}

// REQUIREMENT stays as it is, unless a C++ library is the reason.
static int hasNoCxx(const char *resources, const char *path, const char **requirement, char *why, size_t size) {
    Walk w = {.resources = resources, .requirement = *requirement, .why = why, .size = size};
    add(&w, path);
    for (w.now = w.first; !w.refused && w.now; w.now = w.now->next) EHImageEach(&w.now->image, EHImageLoads, look, &w);
    for (Library *l = w.first, *next; l; l = next) {
        next = l->next;
        free(l->header);
        free(l);
    }
    *requirement = w.requirement;
    return !w.refused;
}

// OPEN is 0 to see whether they can be opened, as far as that shows without it.
static int loadBefore(const char *resources, const EHJSON *images, int open, char *why, size_t size) {
    char path[PATH_MAX];
    for (const EHJSON *image = EHJSONFirst(images); image; image = EHJSONNext(image)) {
        const char *name = EHJSONString(image);
        if (!name || !fileOf(resources, name, path))
            return EHRefused(why, size, "%s, which must be loaded before an addon, isn't there, or leads to another file", name ? name : "an image");
        if (!open) {
            struct mach_header_64 *header = EHImageRead(path, why, size);
            free(header);
            if (!header) return 0;
        // why: open for as long as the process runs, as the addon is that uses it
        } else if (!dlopen(path, RTLD_NOW | RTLD_GLOBAL)) {
            const char *said = dlerror();
            return EHRefused(why, size, "%s, which must be loaded before an addon, can't be: %s", name, said ? said : "dyld doesn't say why");
        }
    }
    return 1;
}

EHAddonAnswer EHAddonPrepare(const EHReceipt *receipt, const char *resources, const char *path, const char **requirement, char *why, size_t size) {
    const EHJSON *root = EHReceiptRoot(receipt), *addon = NULL;
    const EHJSON *addons = EHAt(EHAt(root, F(receipt, "requirements")), F(requirements, "node"));
    const EHJSON *loads = EHAt(EHAt(root, F(receipt, "files")), F(files, "load_before"));
    char name[PATH_MAX];
    *requirement = "addon";
    if (!path || path[0] != '/') return EHRefused(why, size, "%s isn't an absolute path", path ? path : "nothing"), EHAddonRefused;
    if (!EHImageHas(path)) {
        EHRefused(why, size, "%s isn't there, or has no x86_64 image", path);
        if (!dlopen_preflight(path)) return *requirement = NULL, EHAddonNodeFails;
        return EHRefused(why, size, "%s isn't there, or has no x86_64 image, and dyld would open another file", path), EHAddonRefused;
    }
    if (EHBundlePath(resources, path, name, sizeof name))
        for (addon = EHJSONFirst(addons); addon && !EHNameSame(EHTextAt(addon, F(node-addon, "path")), name);) addon = EHJSONNext(addon);
    if (!addon) return EHRefused(why, size, "%s is no addon that the app's receipt has", path), EHAddonRefused;
    if (!EHAt(addon, F(node-addon, "cxx_runtime")) && !hasNoCxx(resources, path, requirement, why, size)) return EHAddonRefused;
    for (int open = 0; open < 2; open++)
        for (const EHJSON *load = EHJSONFirst(loads); load; load = EHJSONNext(load))
            if (EHNameSame(EHTextAt(load, F(load, "addon")), name) && !loadBefore(resources, EHAt(load, F(load, "images")), open, why, size))
                return EHAddonRefused;
    *requirement = NULL;
    return EHAddonReady;
}
#endif
