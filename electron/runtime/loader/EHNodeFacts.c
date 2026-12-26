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

#include <errno.h>
#include <limits.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#define SCHEMA 1
#define MODULE_VERSION 137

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

// --- embedding.json. Schema 1 has exactly the keys below: anything more, less or other is refused, because a reader
// that skipped a key could miss the one that rules this Node out

enum kind { NUMBER, TEXT, TEXTS, OBJECT };

struct key {
    const char *name;
    enum kind kind;
    int number;              // a NUMBER's only good value; 0 for any
    char *text;              // where a TEXT goes
    size_t size;
    const struct key *keys;  // an OBJECT's
    int count;
};

struct reader {
    const char *p;
    const char *file;
    char *why;
    size_t size;
};

static int malformed(struct reader *r, const char *what) { return refuse(r->why, r->size, "%s: %s", r->file, what); }

static void skip_space(struct reader *r) { r->p += strspn(r->p, " \t\r\n"); }

static int take(struct reader *r, char c) {
    skip_space(r);
    if (*r->p != c) return 0;
    r->p++;
    return 1;
}

// A string. OUT may be NULL, to pass over it. \u and bytes outside ASCII are refused: nothing here has a use for them.
static int read_text(struct reader *r, const char *name, char *out, size_t size) {
    static const char escaped[] = "\"\\/bfnrt", meant[] = "\"\\/\b\f\n\r\t";
    size_t n = 0;
    if (!take(r, '"')) return refuse(r->why, r->size, "%s: %s is not a string", r->file, name);
    for (; *r->p != '"'; r->p++) {
        char c = *r->p;
        if (c == '\\') {
            const char *at = *++r->p ? strchr(escaped, *r->p) : NULL;
            if (!at) return refuse(r->why, r->size, "%s: %s holds an escape this can't read", r->file, name);
            c = meant[at - escaped];
        }
        if (c < ' ' || c == 0x7f) return refuse(r->why, r->size, "%s: %s holds a character this can't read", r->file, name);
        if (!out) continue;
        if (n + 1 >= size) return refuse(r->why, r->size, "%s: %s is too long", r->file, name);
        out[n++] = c;
    }
    r->p++;
    if (out) out[n] = '\0';
    return 0;
}

static int read_number(struct reader *r, const struct key *key) {
    int value;
    const char *end;
    skip_space(r);
    end = release_number(r->p, &value);
    if (!end || strchr(".eE", *end)) return refuse(r->why, r->size, "%s: %s is not a whole number", r->file, key->name);
    r->p = end;
    if (key->number && value != key->number)
        return refuse(r->why, r->size, "%s: %s is %d, not %d", r->file, key->name, value, key->number);
    return 0;
}

static int read_texts(struct reader *r, const struct key *key) {
    if (!take(r, '[')) return refuse(r->why, r->size, "%s: %s is not a list", r->file, key->name);
    if (take(r, ']')) return 0;
    do
        if (read_text(r, key->name, NULL, 0) != 0) return -1;
    while (take(r, ','));
    return take(r, ']') ? 0 : refuse(r->why, r->size, "%s: %s is not a list", r->file, key->name);
}

static int read_object(struct reader *r, const struct key *keys, int count) {
    unsigned seen = 0;
    int i;
    if (!take(r, '{')) return malformed(r, "no object where one belongs");
    do {
        char name[64];
        int failed;
        if (read_text(r, "a key", name, sizeof name) != 0) return -1;
        for (i = 0; i < count && strcmp(name, keys[i].name) != 0; i++) {}
        if (i == count) return refuse(r->why, r->size, "%s: %s is not a key of schema %d", r->file, name, SCHEMA);
        if (seen & 1u << i) return refuse(r->why, r->size, "%s: %s is there twice", r->file, name);
        seen |= 1u << i;
        if (!take(r, ':')) return malformed(r, "a key without a value");
        switch (keys[i].kind) {
        case NUMBER: failed = read_number(r, &keys[i]); break;
        case TEXT: failed = read_text(r, name, keys[i].text, keys[i].size); break;
        case TEXTS: failed = read_texts(r, &keys[i]); break;
        default: failed = read_object(r, keys[i].keys, keys[i].count); break;
        }
        if (failed) return -1;
    } while (take(r, ','));
    if (!take(r, '}')) return malformed(r, "an object that doesn't end");
    for (i = 0; i < count; i++)
        if (!(seen & 1u << i)) return refuse(r->why, r->size, "%s: %s is missing", r->file, keys[i].name);
    return 0;
}

// The whole of FILE as a string, to free.
static char *contents(const char *file, char *why, size_t size) {
    enum { LIMIT = 65536 };
    char *text = malloc(LIMIT + 1);
    size_t n;
    int failed;
    FILE *f = fopen(file, "rb");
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

static const char *leaf(const char *path) {
    const char *slash = strrchr(path, '/');
    return slash ? slash + 1 : path;
}

int EHNodeFactsRead(const char *prefix, EHNodeFacts *out, char *why, size_t size) {
    char file[1024], real[PATH_MAX], node[32], arch[32], macos[32], dylib[1024], name[256], snapshot[1024], headers[1024];
    EHNodeFacts facts;
    const struct key runtime[] = {
        {"product", TEXT, 0, facts.cxx_product, sizeof facts.cxx_product, NULL, 0},
        {"min_version", TEXT, 0, facts.cxx_min, sizeof facts.cxx_min, NULL, 0},
    };
    const struct key keys[] = {
        {"schema", NUMBER, SCHEMA, NULL, 0, NULL, 0},
        {"release", TEXT, 0, facts.release, sizeof facts.release, NULL, 0},
        {"node_version", TEXT, 0, node, sizeof node, NULL, 0},
        {"module_version", NUMBER, MODULE_VERSION, NULL, 0, NULL, 0},
        {"napi_version", NUMBER, 0, NULL, 0, NULL, 0},
        {"arch", TEXT, 0, arch, sizeof arch, NULL, 0},
        {"min_macos", TEXT, 0, macos, sizeof macos, NULL, 0},
        {"dylib", TEXT, 0, dylib, sizeof dylib, NULL, 0},
        {"install_name", TEXT, 0, name, sizeof name, NULL, 0},
        {"startup_snapshot", TEXT, 0, snapshot, sizeof snapshot, NULL, 0},
        {"headers", TEXT, 0, headers, sizeof headers, NULL, 0},
        {"cxx_runtime", OBJECT, 0, NULL, 0, runtime, sizeof runtime / sizeof *runtime},
        {"defines", TEXTS, 0, NULL, 0, NULL, 0},
        {"cxxflags", TEXTS, 0, NULL, 0, NULL, 0},
    };
    struct reader r;
    char *text;
    int failed;

    memset(&facts, 0, sizeof facts);
    if (!realpath(prefix, real)) return refuse(why, size, "%s: %s", prefix, strerror(errno));
    if (snprintf(facts.prefix, sizeof facts.prefix, "%s", real) >= (int)sizeof facts.prefix)
        return refuse(why, size, "the prefix is too long");
    if (find_file(facts.prefix, "embedding.json", "share/node/embedding.json", 0, file, why, size) != 0) return -1;
    text = contents(file, why, size);
    if (!text) return -1;
    r.p = text;
    r.file = file;
    r.why = why;
    r.size = size;
    failed = read_object(&r, keys, sizeof keys / sizeof *keys);
    if (!failed) {
        skip_space(&r);
        if (*r.p) failed = malformed(&r, "more than one object");
    }
    free(text);
    if (failed) return -1;

    if (strcmp(arch, "x86_64") != 0) return refuse(why, size, "%s: arch is %s, not x86_64", file, arch);
    if (strcmp(macos, "10.9") != 0) return refuse(why, size, "%s: min_macos is %s, not 10.9", file, macos);
    if (EHReleaseAtLeast(facts.release, facts.release) != 1)
        return refuse(why, size, "%s: release is not X.Y.Z-mavericks.N: %s", file, facts.release);
    if (strncmp(facts.release, node, strlen(node)) != 0 || facts.release[strlen(node)] != '-')
        return refuse(why, size, "%s: release %s is not of node_version %s", file, facts.release, node);
    if (EHReleaseAtLeast(facts.cxx_min, facts.cxx_min) != 1)
        return refuse(why, size, "%s: min_version is not X.Y.Z-mavericks.N: %s", file, facts.cxx_min);
    if (strncmp(name, "@rpath/", 7) != 0 || strcmp(name + 7, leaf(dylib)) != 0)
        return refuse(why, size, "%s: install_name is %s, but the dylib is %s", file, name, dylib);
    if (!stays_inside(headers)) return refuse(why, size, "headers leaves the prefix: %s", headers);
    if (find_file(facts.prefix, "dylib", dylib, 0, facts.libnode, why, size) != 0) return -1;
    if (find_file(facts.prefix, "startup_snapshot", snapshot, 1, facts.snapshot, why, size) != 0) return -1;
    *out = facts;
    return 0;
}

// --- the images

#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>

extern const struct mach_header_64 __dso_handle;   // ld64: the image this file is linked into

struct image {
    const struct mach_header_64 *header;
    const char *path;        // as dyld opened it
};

// Calls EACH for the string of every load command in COMMANDS, until one answers nonzero, and returns that answer.
static int each_string(const struct mach_header_64 *header, const uint32_t *commands, int (*each)(void *, const char *),
                       void *context) {
    const char *p = (const char *)(header + 1);
    uint32_t i;
    for (i = 0; i < header->ncmds; i++) {
        const struct load_command *c = (const struct load_command *)(const void *)p;
        const uint32_t *wanted;
        for (wanted = commands; *wanted; wanted++)
            if (c->cmd == *wanted) {
                // The string's offset is the field after cmd and cmdsize in both dylib_command and rpath_command
                int answer = each(context, p + ((const struct rpath_command *)c)->path.offset);
                if (answer) return answer;
            }
        p += c->cmdsize;
    }
    return 0;
}

static const uint32_t loads[] = {LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB, LC_LOAD_UPWARD_DYLIB, LC_LAZY_LOAD_DYLIB, 0};
static const uint32_t rpaths[] = {LC_RPATH, 0};
static const uint32_t names[] = {LC_ID_DYLIB, 0};

// A libnode is known by its name, in its load command or as a file. A copy with both changed is not seen: that takes
// somebody who means to, and they could load any other code here.
static int is_libnode(const char *path) {
    const char *name = leaf(path), *dot = strrchr(name, '.');
    return strncmp(name, "libnode.", 8) == 0 && dot && strcmp(dot, ".dylib") == 0;
}

static int named_libnode(void *context, const char *name) {
    (void)context;
    return is_libnode(name);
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

// PATH with a leading @loader_path or @executable_path replaced, or as it is.
static int expand(const struct image *image, const char *path, char out[PATH_MAX]) {
    char base[PATH_MAX];
    const char *rest = path;
    uint32_t room = sizeof base;
    base[0] = '\0';
    if (strncmp(path, "@loader_path/", 13) == 0) {
        if (snprintf(base, sizeof base, "%s", image->path) >= (int)sizeof base) return -1;
        rest = path + 12;
    } else if (strncmp(path, "@executable_path/", 17) == 0) {
        if (_NSGetExecutablePath(base, &room) != 0) return -1;
        rest = path + 16;
    }
    if (base[0]) {
        char *slash = strrchr(base, '/');
        if (!slash) return -1;   // dyld was given a path without a directory
        *slash = '\0';
    }
    return snprintf(out, PATH_MAX, "%s%s", base, rest) < PATH_MAX ? 0 : -1;
}

struct search {
    const struct image *image;
    const char *name;        // what follows @rpath/
    char *real;
};

static int try_rpath(void *context, const char *rpath) {
    struct search *s = context;
    char directory[PATH_MAX], path[PATH_MAX];
    if (expand(s->image, rpath, directory) != 0) return 0;
    if (snprintf(path, sizeof path, "%s/%s", directory, s->name) >= (int)sizeof path) return 0;
    return realpath(path, s->real) != NULL;
}

// The real path of the libc++ that IMAGE's own load commands name.
static int find_libcxx(const struct image *image, char real[PATH_MAX], char *why, size_t size) {
    struct libcxx_load load = {NULL, 0};
    char path[PATH_MAX];
    each_string(image->header, loads, note_libcxx, &load);
    if (load.count == 0) return refuse(why, size, "%s loads no libc++", image->path);
    if (load.count > 1) return refuse(why, size, "%s loads %d libc++ libraries", image->path, load.count);
    if (strncmp(load.name, "@rpath/", 7) == 0) {
        struct search s;
        s.image = image;
        s.name = load.name + 7;
        s.real = real;
        if (each_string(image->header, rpaths, try_rpath, &s)) return 0;
    } else if (expand(image, load.name, path) == 0 && realpath(path, real)) {
        return 0;
    }
    return refuse(why, size, "%s loads %s, which its rpaths don't find", image->path, load.name);
}

static int same_name(void *name, const char *other) { return strcmp(name, other) == 0; }

// The libc++ at REAL is mapped, and no other image goes by its install name: dyld gives a library the first image that has
// the name it asks for, so with two, libnode may be on either.
static int check_only_libcxx(const char *real, char *why, size_t size) {
    uint32_t i;
    char path[PATH_MAX], name[PATH_MAX];
    const struct mach_header_64 *found = NULL;
    for (i = 0; i < _dyld_image_count(); i++) {
        const char *opened = _dyld_get_image_name(i);
        if (opened && realpath(opened, path) && strcmp(path, real) == 0)
            found = (const struct mach_header_64 *)_dyld_get_image_header(i);
    }
    if (!found) return refuse(why, size, "libnode's libc++ is %s, but another was loaded in its place", real);
    if (!each_string(found, names, copy_name, name)) return refuse(why, size, "%s has no install name", real);
    for (i = 0; i < _dyld_image_count(); i++) {
        const struct mach_header_64 *header = (const struct mach_header_64 *)_dyld_get_image_header(i);
        if (header && header != found && header->magic == MH_MAGIC_64 && each_string(header, names, same_name, name))
            return refuse(why, size, "%s is loaded as well as libnode's libc++, %s, and has its name", _dyld_get_image_name(i),
                          real);
    }
    return 0;
}

static int plist_text(CFDictionaryRef plist, CFStringRef key, char *out, CFIndex size) {
    CFTypeRef value = CFDictionaryGetValue(plist, key);
    return value && CFGetTypeID(value) == CFStringGetTypeID() &&
        CFStringGetCString((CFStringRef)value, out, size, kCFStringEncodingUTF8);
}

// The product and version of the prefix LIBRARY is in, from the nearest mavergreen.plist above it.
static int product_of(const char *library, char product[64], char version[64], char *why, size_t size) {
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

int EHNodeImagesCheck(const EHNodeFacts *facts, char *why, size_t size) {
    struct image node = {NULL, NULL}, self = {&__dso_handle, NULL};
    char path[PATH_MAX], node_cxx[PATH_MAX], self_cxx[PATH_MAX], product[64], version[64];
    uint32_t i;
    int at_least;
    for (i = 0; i < _dyld_image_count(); i++) {
        const struct mach_header *header = _dyld_get_image_header(i);
        struct image image;
        image.header = (const struct mach_header_64 *)header;
        image.path = _dyld_get_image_name(i);
        if (!header || !image.path || header->magic != MH_MAGIC_64) continue;
        if (image.header == self.header) self.path = image.path;
        if (!is_libnode(image.path) && !each_string(image.header, names, named_libnode, NULL)) continue;
        if (!realpath(image.path, path) || strcmp(path, facts->libnode) != 0)
            return refuse(why, size, "%s is loaded, and the only libnode may be %s", image.path, facts->libnode);
        if (node.header) return refuse(why, size, "%s is loaded twice", facts->libnode);
        node = image;
    }
    if (!node.header) return refuse(why, size, "no libnode is loaded");
    if (!self.path) return refuse(why, size, "dyld doesn't list the image that asks");

    if (find_libcxx(&node, node_cxx, why, size) != 0 || find_libcxx(&self, self_cxx, why, size) != 0) return -1;
    if (strcmp(node_cxx, self_cxx) != 0)
        return refuse(why, size, "%s is on %s, but libnode is on %s", self.path, self_cxx, node_cxx);
    if (check_only_libcxx(node_cxx, why, size) != 0) return -1;
    if (product_of(node_cxx, product, version, why, size) != 0) return -1;
    if (strcmp(product, facts->cxx_product) != 0)
        return refuse(why, size, "%s is %s, not %s", node_cxx, product, facts->cxx_product);
    at_least = EHReleaseAtLeast(version, facts->cxx_min);
    if (at_least < 0) return refuse(why, size, "%s has a version that isn't X.Y.Z-mavericks.N: %s", node_cxx, version);
    if (!at_least)
        return refuse(why, size, "%s is %s %s, older than %s", node_cxx, product, version, facts->cxx_min);
    return 0;
}
#endif
