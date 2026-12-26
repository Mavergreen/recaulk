// What the installed node24 says about itself, and whether the process really has it.
//
// The core and runasnode each compile this file in. EHNodeImagesCheck then judges the image it is part of, so calling
// another library's copy says nothing about the caller.
//
// A libc++ is found by its loader's load commands, never by a symbol or by its file name. `operator new` and the rest are
// weak, so dyld may point them into any other C++ library, and WebKit's private copy is a libc++.1.dylib as well.
#ifndef __APPLE__
#define _XOPEN_SOURCE 700
#endif
#include "EHNodeFacts.h"
#include "EHImage.h"
#include "EHJSON.h"

#include <errno.h>
#include <limits.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#define SCHEMA 1

static int refuse(char *why, size_t size, const char *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    if (size) vsnprintf(why, size, format, arguments);
    va_end(arguments);
    return -1;
}

// --- releases

// One number, without a leading zero, that fits an int. NULL if there is none.
static const char *release_number(const char *s, int *value) {
    int digits = 0;
    *value = 0;
    for (; *s >= '0' && *s <= '9'; s++) {
        if (digits && *value == 0) return NULL;
        if (++digits > 9) return NULL;
        *value = *value * 10 + (*s - '0');
    }
    return digits ? s : NULL;
}

static int release_parts(const char *s, int parts[4]) {
    static const char *const after[4] = {".", ".", "-mavericks.", ""};
    int i;
    for (i = 0; i < 4; i++) {
        size_t length = strlen(after[i]);
        s = release_number(s, &parts[i]);
        if (!s || strncmp(s, after[i], length) != 0) return -1;
        s += length;
    }
    return *s ? -1 : 0;
}

int EHReleaseAtLeast(const char *have, const char *want) {
    int h[4], w[4], i;
    if (release_parts(have, h) != 0 || release_parts(want, w) != 0) return -1;
    for (i = 0; i < 4; i++)
        if (h[i] != w[i]) return h[i] > w[i];
    return 1;
}

// --- embedding.json

static int no_fact(char *why, size_t size, const char *file, const char *name) {
    return refuse(why, size, "%s has no %s that can be read", file, name);
}

static int text_of(const EHJSON *object, const char *name, char *out, size_t room, const char *file, char *why, size_t size) {
    const char *text = EHJSONString(EHJSONMember(object, name));
    if (!text || !*text || strlen(text) >= room) return no_fact(why, size, file, name);
    strcpy(out, text);
    return 0;
}

static int number_of(const EHJSON *object, const char *name, int64_t *out, const char *file, char *why, size_t size) {
    *out = EHJSONInteger(EHJSONMember(object, name));
    return *out > 0 ? 0 : no_fact(why, size, file, name);
}

// The whole of FILE as a string, to free.
static char *contents(const char *file, char *why, size_t size) {
    enum { LIMIT = 65536 };
    char *text = malloc(LIMIT + 1);
    size_t n;
    int failed;
    struct stat st;
    FILE *f;
    // a FIFO would wait for a writer
    if (!stat(file, &st) && !S_ISREG(st.st_mode)) {
        free(text);
        refuse(why, size, "%s: not a regular file", file);
        return NULL;
    }
    f = fopen(file, "rb");
    if (!f || !text) {
        refuse(why, size, "%s: %s", file, strerror(errno));
        if (f) fclose(f);
        free(text);
        return NULL;
    }
    n = fread(text, 1, LIMIT + 1, f);
    failed = ferror(f);
    fclose(f);
    if (failed || n > LIMIT || memchr(text, '\0', n)) {
        refuse(why, size, "%s: %s", file, failed ? "can't be read" : n > LIMIT ? "too big" : "holds a zero byte");
        free(text);
        return NULL;
    }
    text[n] = '\0';
    return text;
}

// --- the files it names

static int stays_inside(const char *path) {
    const char *p = path;
    if (!*path || *path == '/') return 0;
    while (p) {
        if (strncmp(p, "..", 2) == 0 && (p[2] == '/' || !p[2])) return 0;
        p = strchr(p, '/');
        if (p) p++;
    }
    return 1;
}

// The real path of PREFIX/PATH. With MAY_BE_MISSING, an empty string if there is no such file.
static int find_file(const char *prefix, const char *key, const char *path, int may_be_missing, char out[1024], char *why,
                     size_t size) {
    char joined[2048], real[PATH_MAX];
    struct stat st;
    size_t length = strlen(prefix);
    if (!stays_inside(path)) return refuse(why, size, "%s leaves the prefix: %s", key, path);
    if (snprintf(joined, sizeof joined, "%s/%s", prefix, path) >= (int)sizeof joined)
        return refuse(why, size, "%s is too long", key);
    if (!realpath(joined, real)) {
        if (may_be_missing && errno == ENOENT) {
            out[0] = '\0';
            return 0;
        }
        return refuse(why, size, "%s: %s", joined, strerror(errno));
    }
    if (strncmp(real, prefix, length) != 0 || real[length] != '/')
        return refuse(why, size, "%s leaves the prefix: %s is %s", key, joined, real);
    if (stat(real, &st) != 0) return refuse(why, size, "%s: %s", real, strerror(errno));
    if (!S_ISREG(st.st_mode)) return refuse(why, size, "%s: not a regular file", real);
    if (snprintf(out, 1024, "%s", real) >= 1024) return refuse(why, size, "%s is too long", key);
    return 0;
}

// The text of PREFIX's embedding.json, for free(), and in FACTS the prefix's real path.
static char *embedding_of(const char *prefix, EHNodeFacts *facts, char file[1024], char *why, size_t size) {
    char real[PATH_MAX];
    memset(facts, 0, sizeof *facts);
    if (!realpath(prefix, real)) refuse(why, size, "%s: %s", prefix, strerror(errno));
    else if (snprintf(facts->prefix, sizeof facts->prefix, "%s", real) >= (int)sizeof facts->prefix) refuse(why, size, "the prefix is too long");
    else if (!find_file(facts->prefix, "embedding.json", "share/node/embedding.json", 0, file, why, size)) return contents(file, why, size);
    return NULL;
}

static int facts_from(const char *text, const char *file, EHNodeFacts *facts, char *why, size_t size) {
    char dylib[1024], snapshot[1024], reason[200] = "";
    EHJSON *e = EHJSONParse(text, strlen(text), 0, reason, sizeof reason);
    const EHJSON *runtime = EHJSONMember(e, "cxx_runtime");
    int failed;
    if (!e) return refuse(why, size, "%s: %s", file, reason);
    // the schema comes first, because another one's keys may be others, or mean something else
    failed = EHJSONInteger(EHJSONMember(e, "schema")) != SCHEMA ? refuse(why, size, "%s is not of schema %d", file, SCHEMA)
        : text_of(e, "release", facts->release, sizeof facts->release, file, why, size) ||
          text_of(e, "node_version", facts->version, sizeof facts->version, file, why, size) ||
          number_of(e, "module_version", &facts->modules, file, why, size) || number_of(e, "napi_version", &facts->napi, file, why, size) ||
          text_of(runtime, "product", facts->cxx_product, sizeof facts->cxx_product, file, why, size) ||
          text_of(runtime, "min_version", facts->cxx_min, sizeof facts->cxx_min, file, why, size) ||
          text_of(e, "dylib", dylib, sizeof dylib, file, why, size) ||
          text_of(e, "startup_snapshot", snapshot, sizeof snapshot, file, why, size) ||
          find_file(facts->prefix, "dylib", dylib, 0, facts->libnode, why, size) ||
          find_file(facts->prefix, "startup_snapshot", snapshot, 1, facts->snapshot, why, size);
    EHJSONFree(e);
    return failed ? -1 : 0;
}

int EHNodeFactsRead(const char *prefix, EHNodeFacts *out, char *why, size_t size) {
    char file[1024];
    EHNodeFacts facts;
    char *text = embedding_of(prefix, &facts, file, why, size);
    int failed = !text || facts_from(text, file, &facts, why, size);
    free(text);
    if (failed) return -1;
    *out = facts;
    return 0;
}

// --- the images

#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>

extern const struct mach_header_64 __dso_handle;   // ld64: the image this file is linked into

static const char *leaf(const char *path) {
    const char *slash = strrchr(path, '/');
    return slash ? slash + 1 : path;
}

// A libnode is known by its name, in its load command or as a file. A copy with both changed is not seen: that takes
// somebody who means to, and they could load any other code here.
int EHIsLibnode(const char *path) {
    const char *name = leaf(path), *dot = strrchr(name, '.');
    return strncmp(name, "libnode.", 8) == 0 && dot && strcmp(dot, ".dylib") == 0;
}

static int named_libnode(void *context, const char *name) {
    (void)context;
    return EHIsLibnode(name);
}

static int copy_name(void *out, const char *name) { return snprintf(out, PATH_MAX, "%s", name) < PATH_MAX; }

static int is_libcxx(const char *name) { return strncmp(leaf(name), "libc++.", 7) == 0; }

struct libcxx_load {
    const char *name;
    int count;
};

static int note_libcxx(void *context, const char *name) {
    struct libcxx_load *found = context;
    if (is_libcxx(name)) {
        found->name = name;
        found->count++;
    }
    return 0;
}

// The real path of the libc++ that IMAGE's own load commands name.
static int find_libcxx(const EHImage *image, char real[PATH_MAX], char *why, size_t size) {
    struct libcxx_load load = {NULL, 0};
    EHImageEach(image, EHImageLoads, note_libcxx, &load);
    if (load.count == 0) return refuse(why, size, "%s loads no libc++", image->path);
    if (load.count > 1) return refuse(why, size, "%s loads %d libc++ libraries", image->path, load.count);
    if (EHImageFind(image, load.name, real)) return 0;
    return refuse(why, size, "%s loads %s, which its rpaths don't find", image->path, load.name);
}

static int same_name(void *name, const char *other) { return strcmp(name, other) == 0; }

// The libc++ at REAL is mapped, and no other image goes by its install name: dyld gives a library the first image that has
// the name it asks for, so with two, libnode may be on either.
static int check_only_libcxx(const char *real, char *why, size_t size) {
    uint32_t i;
    char path[PATH_MAX], name[PATH_MAX];
    EHImage found = {NULL, NULL};
    for (i = 0; i < _dyld_image_count(); i++) {
        const char *opened = _dyld_get_image_name(i);
        if (opened && realpath(opened, path) && strcmp(path, real) == 0)
            found.header = (const struct mach_header_64 *)_dyld_get_image_header(i);
    }
    if (!found.header) return refuse(why, size, "libnode's libc++ is %s, but another was loaded in its place", real);
    if (!EHImageEach(&found, EHImageNames, copy_name, name)) return refuse(why, size, "%s has no install name", real);
    for (i = 0; i < _dyld_image_count(); i++) {
        EHImage other = {(const struct mach_header_64 *)_dyld_get_image_header(i), NULL};
        if (other.header && other.header != found.header && other.header->magic == MH_MAGIC_64 &&
            EHImageEach(&other, EHImageNames, same_name, name))
            return refuse(why, size, "%s is loaded as well as libnode's libc++, %s, and has its name", _dyld_get_image_name(i),
                          real);
    }
    return 0;
}

static int plist_text(CFDictionaryRef plist, CFStringRef key, char *out, CFIndex size) {
    CFTypeRef value = CFDictionaryGetValue(plist, key);
    return value && CFGetTypeID(value) == CFStringGetTypeID() &&
        CFStringGetCString((CFStringRef)value, out, size, kCFStringEncodingUTF8) && *out;
}

int EHProductOf(const char *library, char product[64], char version[64], char *why, size_t size) {
    char directory[PATH_MAX], file[PATH_MAX + 32], *slash;
    struct stat st;
    char *text;
    CFDataRef data;
    CFPropertyListRef plist;
    int read;
    snprintf(directory, sizeof directory, "%s", library);
    do {
        slash = strrchr(directory, '/');
        if (!slash) return refuse(why, size, "%s is in no Mavergreen product", library);
        *slash = '\0';
        snprintf(file, sizeof file, "%s/mavergreen.plist", directory);
    } while (stat(file, &st) != 0);
    text = contents(file, why, size);
    if (!text) return -1;
    data = CFDataCreate(NULL, (const UInt8 *)text, (CFIndex)strlen(text));
    free(text);
    plist = data ? CFPropertyListCreateWithData(NULL, data, kCFPropertyListImmutable, NULL, NULL) : NULL;
    if (data) CFRelease(data);
    read = plist && CFGetTypeID(plist) == CFDictionaryGetTypeID() &&
        plist_text((CFDictionaryRef)plist, CFSTR("product"), product, 64) &&
        plist_text((CFDictionaryRef)plist, CFSTR("version"), version, 64);
    if (plist) CFRelease(plist);
    return read ? 0 : refuse(why, size, "%s names no product and version", file);
}

int EHNodeInstalledRead(const char *prefix, EHNodeInstalled *out, char *why, size_t size) {
    char file[1024], real[PATH_MAX];
    EHImage node = {NULL, out->facts.libnode};
    struct mach_header_64 *header = NULL;
    memset(out, 0, sizeof *out);
    if (size) why[0] = '\0';
    out->embedding = embedding_of(prefix, &out->facts, file, why, size);
    if (!out->embedding) return 0;
    out->length = strlen(out->embedding);
    if (facts_from(out->embedding, file, &out->facts, why, size) != 0) return 0;
    node.header = header = EHImageRead(out->facts.libnode, why, size);
    if (header && !find_libcxx(&node, real, why, size) && EHProductOf(real, out->product, out->version, why, size)) {
        out->product[0] = out->version[0] = '\0';
    }
    free(header);
    return out->product[0] != '\0';
}

// NODE gets the one libnode that is loaded, if it is the one of FACTS.
static int loaded_libnode(const EHNodeFacts *facts, EHImage *node, char *why, size_t size) {
    char path[PATH_MAX];
    uint32_t i;
    node->header = NULL;
    for (i = 0; i < _dyld_image_count(); i++) {
        const struct mach_header *header = _dyld_get_image_header(i);
        EHImage image;
        image.header = (const struct mach_header_64 *)header;
        image.path = _dyld_get_image_name(i);
        if (!header || !image.path || header->magic != MH_MAGIC_64) continue;
        if (!EHIsLibnode(image.path) && !EHImageEach(&image, EHImageNames, named_libnode, NULL)) continue;
        if (!realpath(image.path, path) || strcmp(path, facts->libnode) != 0)
            return refuse(why, size, "%s is loaded, and the only libnode may be %s", image.path, facts->libnode);
        if (node->header) return refuse(why, size, "%s is loaded twice", facts->libnode);
        *node = image;
    }
    return node->header ? 0 : refuse(why, size, "no libnode is loaded");
}

static int loaded_libcxx(const EHNodeFacts *facts, const char *real, char product[64], char version[64], char *why, size_t size) {
    int at_least;
    if (check_only_libcxx(real, why, size) != 0 || EHProductOf(real, product, version, why, size) != 0) return -1;
    if (strcmp(product, facts->cxx_product) != 0) return refuse(why, size, "%s is %s, not %s", real, product, facts->cxx_product);
    at_least = EHReleaseAtLeast(version, facts->cxx_min);
    if (at_least < 0) return refuse(why, size, "%s has a version that isn't X.Y.Z-mavericks.N: %s", real, version);
    return at_least ? 0 : refuse(why, size, "%s is %s %s, older than %s", real, product, version, facts->cxx_min);
}

EHNodeLoad EHNodeLoadedCheck(const EHNodeFacts *facts, char product[64], char version[64], char *why, size_t size) {
    EHImage node;
    char cxx[PATH_MAX];
    if (loaded_libnode(facts, &node, why, size) != 0) return EHNodeNotLoaded;
    return find_libcxx(&node, cxx, why, size) != 0 || loaded_libcxx(facts, cxx, product, version, why, size) != 0 ? EHNodeCxxWrong : EHNodeLoaded;
}

int EHNodeImagesCheck(const EHNodeFacts *facts, char *why, size_t size) {
    EHImage node, self = {&__dso_handle, NULL};
    char node_cxx[PATH_MAX], self_cxx[PATH_MAX], product[64], version[64];
    uint32_t i;
    if (loaded_libnode(facts, &node, why, size) != 0) return -1;
    for (i = 0; i < _dyld_image_count(); i++)
        if ((const struct mach_header_64 *)_dyld_get_image_header(i) == self.header) self.path = _dyld_get_image_name(i);
    if (!self.path) return refuse(why, size, "dyld doesn't list the image that asks");

    if (find_libcxx(&node, node_cxx, why, size) != 0 || find_libcxx(&self, self_cxx, why, size) != 0) return -1;
    if (strcmp(node_cxx, self_cxx) != 0)
        return refuse(why, size, "%s is on %s, but libnode is on %s", self.path, self_cxx, node_cxx);
    return loaded_libcxx(facts, node_cxx, product, version, why, size);
}
#endif
