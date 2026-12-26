// spec: electron/runtime/loader/EHNodeFacts.h, EHAddon.h -- what a Mach-O image loads, by its load commands alone. The image
//       is one that dyld has mapped, or the x86_64 one of a file that isn't loaded
#ifndef EHIMAGE_H
#define EHIMAGE_H
#include <limits.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

struct mach_header_64;
typedef struct {
    const struct mach_header_64 *header;
    const char *path;           // as dyld opened it, or the file's
} EHImage;

// The header and the load commands of the x86_64 image in FILE, for free(). Each command is whole, and so is the name in each
// that EHImageEach gives. NULL: refused, and WHY says so.
struct mach_header_64 *EHImageRead(const char *file, char *why, size_t size);

extern const uint32_t EHImageLoads[], EHImageNames[];       // the libraries that it loads; its own install name
// Calls EACH with the name in every load command that is one of COMMANDS, until one answers nonzero, and returns that answer.
int EHImageEach(const EHImage *image, const uint32_t *commands, int (*each)(void *, const char *), void *context);
// Whether FILE has an x86_64 image, damaged or not: 1 or 0, and -1 if that can't be told.
int EHImageHas(const char *file);
// Calls EACH with every path that NAME, which IMAGE loads, leads to by IMAGE's own rpaths, in dyld's order and as dyld would
// open it, until one answers nonzero, and returns that answer. dyld takes the first of them that it can load. IMAGE's own path
// must be as dyld opened it, or would.
int EHImageEachFile(const EHImage *image, const char *name, int (*each)(void *, const char *), void *context);
// The real path of the first of those that has an x86_64 image. 0: there is none.
// platform: dyld also looks along the rpaths of whatever loaded IMAGE, and in the places its variables name. Those aren't here
int EHImageFind(const EHImage *image, const char *name, char real[PATH_MAX]);

#ifdef __cplusplus
}
#endif
#endif
