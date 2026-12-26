// spec: electron/runtime-support/provisional/hfsnames.py -- when two names are one on a Mac's disk, by HFS+'s own table
#ifndef EHNAMES_H
#define EHNAMES_H
#include <stddef.h>
#include <stdint.h>

// What a name is compared by, as UTF-16 units: two names in one directory are one if these are the same. TEXT is LENGTH
// bytes, and OUT has room for three units a byte. Returns how many it wrote. A "/" stays one, and nothing
// moves over it, so a whole path can be given.
size_t EHNameFold(const char *text, size_t length, uint16_t *out);
// Whether a disk that was given one of these names, or paths, has the other: they differ in no more than how Unicode spells
// a character, as a composed name and a decomposed one do. Letter case counts, because realpath gives the disk's own, and on
// a disk that tells cases apart another case is another file. 0 for a NULL, and without memory.
// platform: the kernel leaves combining marks unsorted around a character outside the BMP, so that it writes such a name in
//           another order when it is given back its own. Such a name can be told apart from itself, which refuses
int EHNameSame(const char *a, const char *b);

typedef struct { uint16_t unit, to; } EHNameUnit;
typedef struct { uint16_t unit, to[4]; } EHNameParts;       // 0 after the last
extern const EHNameUnit EHNameFolds[], EHNameClasses[], EHNameCombining[];     // by unit; the last has each range's ends
extern const EHNameParts EHNameDecomposed[];
extern const size_t EHNameFoldCount, EHNameClassCount, EHNameCombiningCount, EHNameDecomposedCount;     // embed-names.py
#endif
