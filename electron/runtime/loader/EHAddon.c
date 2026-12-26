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
    payload[0] = main[0] = 0;
    if (!root || !script) return EHRefused(why, size, "the receipt has no entry");
    if (snprintf(name, sizeof name, InBundle "%s/%s", root, script) >= (int)sizeof name || !fileOf(resources, name, main)) {
        main[0] = 0;
        return EHRefused(why, size, "the app's main script, %s/%s, isn't there, or leads to another file", root, script);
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
    char path[PATH_MAX];
} Library;

typedef struct {
    const char *resources;
    Library *first, *last, *now;
    char *why;
    size_t size;
} Walk;

static int add(Walk *w, const char *path) {
    for (Library *l = w->first; l; l = l->next) if (!strcmp(l->path, path)) return 1;
    Library *l = calloc(1, sizeof *l);
    if (!l) return EHRefused(w->why, w->size, "there is no memory");
    snprintf(l->path, sizeof l->path, "%s", path);
    l->by = w->now;
    if (w->last) w->last->next = l;
    else w->first = l;
    w->last = l;
    if (!(l->header = EHImageRead(path, w->why, w->size))) return 0;
    l->image = (EHImage){l->header, l->path};
    return 1;
}

// spec: contentlib.py, check_addon_links
static int isCxx(const char *name) {
    const char *slash = strrchr(name, '/');
    if (slash) name = slash + 1;
    return !strncmp(name, "libc++", 6) || !strncmp(name, "libstdc++", 9);
}

// 1 ends the walk: refused
static int look(void *context, const char *name) {
    Walk *w = context;
    char real[PATH_MAX], inside[PATH_MAX];
    if (isCxx(name)) {
        EHRefused(w->why, w->size, "%s loads %s, and the receipt has no cxx_runtime for the addon", w->now->path, name);
        return 1;
    }
    // platform: dyld takes an @rpath by the rpaths of the image that asks, and then of those that led to it
    for (const Library *l = w->now; l; l = strncmp(name, "@rpath/", 7) ? NULL : l->by) {
        if (!EHImageFind(&l->image, name, real)) continue;
        return EHBundlePath(w->resources, real, inside, sizeof inside) && !add(w, real);
    }
    return 0;       // it isn't there, and dyld will say so if it is needed
}

static int hasNoCxx(const char *resources, const char *path, char *why, size_t size) {
    Walk w = {.resources = resources, .why = why, .size = size};
    char real[PATH_MAX];
    int ok = realpath(path, real) ? add(&w, real) : EHRefused(why, size, "%s can't be read", path);
    for (w.now = w.first; ok && w.now; w.now = w.now->next) ok = !EHImageEach(&w.now->image, EHImageLoads, look, &w);
    for (Library *l = w.first, *next; l; l = next) {
        next = l->next;
        free(l->header);
        free(l);
    }
    return ok;
}

static int loadBefore(const char *resources, const EHJSON *images, char *why, size_t size) {
    char path[PATH_MAX];
    for (const EHJSON *image = EHJSONFirst(images); image; image = EHJSONNext(image)) {
        const char *name = EHJSONString(image);
        if (!name || !fileOf(resources, name, path))
            return EHRefused(why, size, "%s, which must be loaded before an addon, isn't there, or leads to another file", name ? name : "an image");
        // why: open for as long as the process runs, as the addon is that uses it
        if (!dlopen(path, RTLD_NOW | RTLD_GLOBAL)) {
            const char *said = dlerror();
            return EHRefused(why, size, "%s, which must be loaded before an addon, can't be: %s", name, said ? said : "dyld doesn't say why");
        }
    }
    return 1;
}

int EHAddonPrepare(const EHReceipt *receipt, const char *resources, const char *path, char *why, size_t size) {
    const EHJSON *root = EHReceiptRoot(receipt), *addon = NULL;
    const EHJSON *addons = EHAt(EHAt(root, F(receipt, "requirements")), F(requirements, "node"));
    const EHJSON *loads = EHAt(EHAt(root, F(receipt, "files")), F(files, "load_before"));
    char name[PATH_MAX];
    if (EHBundlePath(resources, path, name, sizeof name))
        for (addon = EHJSONFirst(addons); addon && !EHNameSame(EHTextAt(addon, F(node-addon, "path")), name);) addon = EHJSONNext(addon);
    if (!addon) return EHRefused(why, size, "%s is no addon that the app's receipt has", path);
    if (!EHAt(addon, F(node-addon, "cxx_runtime")) && !hasNoCxx(resources, path, why, size)) return 0;
    for (const EHJSON *load = EHJSONFirst(loads); load; load = EHJSONNext(load))
        if (EHNameSame(EHTextAt(load, F(load, "addon")), name) && !loadBefore(resources, EHAt(load, F(load, "images")), why, size)) return 0;
    return 1;
}
#endif
