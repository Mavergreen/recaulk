// spec: electron/runtime-support/provisional/hfsnames.py -- when two names are one on a Mac's disk, by HFS+'s own table
#ifndef EHNAMES_H
#define EHNAMES_H
#include <stddef.h>
#include <stdint.h>

// What a name is compared by, as UTF-16 units: two names in one directory are one if these are the same. TEXT is LENGTH
// bytes of right UTF-8, and OUT has room for three units a byte. Returns how many it wrote. A "/" stays one, and nothing
// moves over it, so a whole path can be given.
size_t EHNameFold(const char *text, size_t length, uint16_t *out);

typedef struct { uint16_t unit, to; } EHNameUnit;
typedef struct { uint16_t unit, to[4]; } EHNameParts;       // 0 after the last
extern const EHNameUnit EHNameFolds[], EHNameClasses[], EHNameCombining[];     // by unit; the last has each range's ends
extern const EHNameParts EHNameDecomposed[];
extern const size_t EHNameFoldCount, EHNameClassCount, EHNameCombiningCount, EHNameDecomposedCount;     // embed-names.py
#endif
