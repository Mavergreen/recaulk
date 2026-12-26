#ifdef __APPLE__
#include "EHImage.h"
#include "EHJSON.h"

#include <errno.h>
#include <fcntl.h>
#include <libkern/OSByteOrder.h>
#include <mach-o/dyld.h>
#include <mach-o/fat.h>
#include <mach-o/loader.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

enum { MaxCommands = 1 << 20, MaxSlices = 32 };

const uint32_t EHImageLoads[] = {LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB, LC_LOAD_UPWARD_DYLIB, LC_LAZY_LOAD_DYLIB, 0};
const uint32_t EHImageNames[] = {LC_ID_DYLIB, 0};
static const uint32_t rpaths[] = {LC_RPATH, 0};

static int isOneOf(const uint32_t *commands, uint32_t command) {
    while (*commands && *commands != command) commands++;
    return *commands != 0;
}

// The offset of a command's string is the field after cmd and cmdsize, in both dylib_command and rpath_command.
static const char *nameIn(const struct load_command *c) {
    return (const char *)c + ((const struct rpath_command *)(const void *)c)->path.offset;
}

static int isWhole(const struct mach_header_64 *header) {
    const char *p = (const char *)(header + 1);
    uint32_t left = header->sizeofcmds;
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *c = (const struct load_command *)(const void *)p;
        if (left < sizeof *c || c->cmdsize < sizeof *c || c->cmdsize > left || c->cmdsize % 4) return 0;
        if (isOneOf(EHImageLoads, c->cmd) || isOneOf(EHImageNames, c->cmd) || isOneOf(rpaths, c->cmd)) {
            if (c->cmdsize < sizeof(struct rpath_command)) return 0;
            uint32_t at = ((const struct rpath_command *)(const void *)c)->path.offset;
            if (at >= c->cmdsize || !memchr(p + at, 0, c->cmdsize - at)) return 0;
        }
        p += c->cmdsize;
        left -= c->cmdsize;
    }
    return 1;
}

static int readAt(int f, void *out, size_t n, off_t at) { return pread(f, out, n, at) == (ssize_t)n; }

// Whether F has an x86_64 image, and AT where. 0: it has none. -1: that can't be told.
// A fat file has one if its table says so, whatever is there.
static int find(int f, off_t *at) {
    uint32_t start[2] = {0, 0};     // the magic, and then a processor or, big-endian, how many slices
    ssize_t n = pread(f, start, sizeof start, *at = 0);
    if (n < 0) return -1;
    if (n < (ssize_t)sizeof start) return 0;
    if (start[0] == MH_MAGIC_64) return start[1] == CPU_TYPE_X86_64;
    if (start[0] != OSSwapHostToBigInt32(FAT_MAGIC)) return 0;
    uint32_t count = OSSwapBigToHostInt32(start[1]);
    for (uint32_t i = 0; i < count && i < MaxSlices; i++) {
        struct fat_arch arch;
        if (!readAt(f, &arch, sizeof arch, (off_t)(sizeof(struct fat_header) + i * sizeof arch))) return -1;
        if (OSSwapBigToHostInt32(arch.cputype) != CPU_TYPE_X86_64) continue;
        *at = OSSwapBigToHostInt32(arch.offset);
        return 1;
    }
    return count > MaxSlices ? -1 : 0;
}

int EHImageHas(const char *file) {
    struct stat s;
    off_t at;
    if (stat(file, &s)) return errno == ENOENT || errno == ENOTDIR || errno == ELOOP ? 0 : -1;
    if (S_ISDIR(s.st_mode)) return 0;
    if (!S_ISREG(s.st_mode)) return -1;
    int f = open(file, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (f < 0) return -1;
    int has = find(f, &at);
    close(f);
    return has;
}

struct mach_header_64 *EHImageRead(const char *file, char *why, size_t size) {
    struct mach_header_64 header, *image = NULL;
    struct stat s;
    // O_NONBLOCK: a FIFO would otherwise wait for a writer
    int f = open(file, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (f >= 0 && !fstat(f, &s) && S_ISREG(s.st_mode)) {
        off_t at;
        if (find(f, &at) == 1 && readAt(f, &header, sizeof header, at) && header.magic == MH_MAGIC_64 && header.cputype == CPU_TYPE_X86_64 &&
            header.sizeofcmds <= MaxCommands && (image = malloc(sizeof header + header.sizeofcmds))) {
            *image = header;
            if (!readAt(f, image + 1, header.sizeofcmds, at + (off_t)sizeof header) || !isWhole(image)) {
                free(image);
                image = NULL;
            }
        }
    }
    if (f >= 0) close(f);
    if (!image) EHRefused(why, size, "%s has no x86_64 image that can be read", file);
    return image;
}

int EHImageEach(const EHImage *image, const uint32_t *commands, int (*each)(void *, const char *), void *context) {
    const char *p = (const char *)(image->header + 1);
    for (uint32_t i = 0; i < image->header->ncmds; i++) {
        const struct load_command *c = (const struct load_command *)(const void *)p;
        int answer = isOneOf(commands, c->cmd) ? each(context, nameIn(c)) : 0;
        if (answer) return answer;
        p += c->cmdsize;
    }
    return 0;
}

// PATH with a leading @loader_path or @executable_path replaced, or as it is. REAL is whether that is where the image's file,
// or the program's, really is, and not a link to it.
static int expand(const EHImage *image, const char *path, int real, char out[PATH_MAX]) {
    char base[PATH_MAX] = "", opened[PATH_MAX];
    const char *rest = path, *file = NULL;
    uint32_t room = sizeof opened;
    if (!strncmp(path, "@loader_path/", 13)) {
        file = image->path;
        rest = path + 12;
    } else if (!strncmp(path, "@executable_path/", 17)) {
        if (_NSGetExecutablePath(opened, &room)) return 0;
        file = opened;
        rest = path + 16;
    }
    if (file) {
        if (real ? !realpath(file, base) : snprintf(base, sizeof base, "%s", file) >= (int)sizeof base) return 0;
        char *slash = strrchr(base, '/');
        if (!slash) return 0;       // dyld was given a path without a directory
        *slash = 0;
    }
    return snprintf(out, PATH_MAX, "%s%s", base, rest) < PATH_MAX;
}

typedef struct {
    const EHImage *image;
    const char *name;               // what follows @rpath/
    int (*each)(void *, const char *);
    void *context;
} Search;

static int tryRpath(void *context, const char *rpath) {
    const Search *s = context;
    char directory[PATH_MAX], path[PATH_MAX];
    return expand(s->image, rpath, 1, directory) && snprintf(path, sizeof path, "%s/%s", directory, s->name) < (int)sizeof path ?
           s->each(s->context, path) : 0;
}

int EHImageEachFile(const EHImage *image, const char *name, int (*each)(void *, const char *), void *context) {
    char path[PATH_MAX];
    int answer = 0;
    if (!strncmp(name, "@rpath/", 7)) return EHImageEach(image, rpaths, tryRpath, &(Search){image, name + 7, each, context});
    // platform: for an image that was opened by a link, dyld takes an rpath's @loader_path from the real file alone. In a name
    //           without @rpath it is the link's directory first, and then the real file's. So it is with @executable_path and a
    //           program that was started by a link (measured on 10.9.5, test_addon.py)
    for (int real = 0; real < 2 && !answer; real++) if (expand(image, name, real, path)) answer = each(context, path);
    return answer;
}

static int takeImage(void *real, const char *file) { return EHImageHas(file) == 1 && realpath(file, real); }

int EHImageFind(const EHImage *image, const char *name, char real[PATH_MAX]) { return EHImageEachFile(image, name, takeImage, real); }
#endif
