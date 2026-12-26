#ifdef __APPLE__
#include "EHImage.h"
#include "EHJSON.h"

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

// Where the x86_64 image is. 0 is also where there is none that can be found: the header then isn't one.
static off_t sliceOf(int f) {
    struct fat_header fat;
    if (!readAt(f, &fat, sizeof fat, 0) || fat.magic != OSSwapHostToBigInt32(FAT_MAGIC)) return 0;
    uint32_t count = OSSwapBigToHostInt32(fat.nfat_arch);
    for (uint32_t i = 0; i < count && i < MaxSlices; i++) {
        struct fat_arch arch;
        if (!readAt(f, &arch, sizeof arch, (off_t)(sizeof fat + i * sizeof arch))) return 0;
        if (OSSwapBigToHostInt32(arch.cputype) == CPU_TYPE_X86_64) return OSSwapBigToHostInt32(arch.offset);
    }
    return 0;
}

struct mach_header_64 *EHImageRead(const char *file, char *why, size_t size) {
    struct mach_header_64 header, *image = NULL;
    struct stat s;
    // O_NONBLOCK: a FIFO would otherwise wait for a writer
    int f = open(file, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (f >= 0 && !fstat(f, &s) && S_ISREG(s.st_mode)) {
        off_t at = sliceOf(f);
        if (readAt(f, &header, sizeof header, at) && header.magic == MH_MAGIC_64 && header.cputype == CPU_TYPE_X86_64 &&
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

// PATH with a leading @loader_path or @executable_path replaced, or as it is.
static int expand(const EHImage *image, const char *path, char out[PATH_MAX]) {
    char base[PATH_MAX] = "";
    const char *rest = path;
    uint32_t room = sizeof base;
    if (!strncmp(path, "@loader_path/", 13)) {
        if (snprintf(base, sizeof base, "%s", image->path) >= (int)sizeof base) return 0;
        rest = path + 12;
    } else if (!strncmp(path, "@executable_path/", 17)) {
        if (_NSGetExecutablePath(base, &room)) return 0;
        rest = path + 16;
    }
    if (base[0]) {
        char *slash = strrchr(base, '/');
        if (!slash) return 0;       // dyld was given a path without a directory
        *slash = 0;
    }
    return snprintf(out, PATH_MAX, "%s%s", base, rest) < PATH_MAX;
}

typedef struct {
    const EHImage *image;
    const char *name;               // what follows @rpath/
    char *real;
} Search;

static int tryRpath(void *context, const char *rpath) {
    Search *s = context;
    char directory[PATH_MAX], path[PATH_MAX];
    return expand(s->image, rpath, directory) && snprintf(path, sizeof path, "%s/%s", directory, s->name) < (int)sizeof path &&
           realpath(path, s->real);
}

int EHImageFind(const EHImage *image, const char *name, char real[PATH_MAX]) {
    char path[PATH_MAX];
    if (strncmp(name, "@rpath/", 7)) return expand(image, name, path) && realpath(path, real);
    return EHImageEach(image, rpaths, tryRpath, &(Search){image, name + 7, real});
}
#endif
