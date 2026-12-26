// spec: electron/content/hfsnames.py -- when two names are one on a Mac's disk, by HFS+'s own table
#ifndef EHNAMES_H
#define EHNAMES_H
#include <stddef.h>
#include <stdint.h>

// What a name is compared by, as UTF-16 units: two names in one directory are one if these are the same. TEXT is LENGTH
// bytes, and OUT has room for three units a byte. Returns how many it wrote. A "/" stays one, and nothing
// moves over it, so a whole path can be given.
size_t EHNameFold(const char *text, size_t length, uint16_t *out);
// Whether two names, or paths, are one as the interface has it at a creation: their NFC is the same. They differ in no more than
// how Unicode spells a character, as a composed name and a decomposed one do. Letter case counts, because realpath gives the
// disk's own, and on a disk that tells cases apart another case is another file. 0 for a NULL, and without memory.
// A disk may hold two such names as two files: HFS+ leaves some characters whole, as U+212A, whose NFC is K, or U+2260, which
// is "=" and U+0338. They count as one here because the app's file keeps its own name on the disk, and the receipt has the NFC
// of it. The rule paths of receipt-schema.json refuses a receipt with two such names among its outputs. A file that is added
// after conversion is in no receipt, so nothing covers it (grammar.md "The recorded set", rule 6): with app.asar/K/p.js recorded,
// one that is later put at app.asar/U+212A/p.js is taken for it.
// A caller opens the file that it was given, never one that it looked up by the receipt's name.
// Two names with one NFC are still told apart if they have combining marks in two orders that HFS+ keeps, as U+0300 and U+0F73,
// and some are that have a character outside the BMP, as U+2F800, whose NFC is U+4E3D. At a creation that only refuses. The
// reader takes a receipt with two such names, which the rule paths refuses. That is a known limit, and lets no file pass for
// another: both compare by EHNameKey, so names that are two to the reader are two at a creation.
// No two names with another NFC are taken for one, but for U+FFFE and U+FFFF, which the kernel writes as the texts %EF%BF%BE
// and %EF%BF%BF.
// platform: the kernel leaves combining marks unsorted around a character outside the BMP, so that it writes such a name in
//           another order when it is given back its own. Such a name can be told apart from itself
int EHNameSame(const char *a, const char *b);
// What EHNameSame compares, for sorting many names: two are one if these are the same. As EHNameFold, but for letter case, the
// characters that HFS+ ignores, and those that it leaves whole.
size_t EHNameKey(const char *text, size_t length, uint16_t *out);

typedef struct { uint16_t unit, to; } EHNameUnit;
typedef struct { uint16_t unit, to[4]; } EHNameParts;       // 0 after the last
extern const EHNameUnit EHNameFolds[], EHNameClasses[], EHNameCombining[];     // by unit; the last has each range's ends
extern const EHNameParts EHNameDecomposed[], EHNameLeftWhole[];     // HFS+'s, and what Unicode has besides
extern const size_t EHNameFoldCount, EHNameClassCount, EHNameCombiningCount, EHNameDecomposedCount, EHNameLeftWholeCount;  // embed-names.py
#endif
