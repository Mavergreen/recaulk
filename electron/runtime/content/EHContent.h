// spec: electron/content/grammar.md "The content's files" -- one content, I = 1 and some C, checked and then read-only
#ifndef EHCONTENT_H
#define EHCONTENT_H
#include "EHJSON.h"

// spec: electron/content/grammar.md "What I = 1 freezes" -- the one interface this reader knows
enum { EHInterface = 1, EHMaxPreferences = 128, EHMaxClassId = 63 };

typedef struct EHContent EHContent;
typedef struct EHSchema EHSchema;           // EHShape.h

const EHContent *EHContentBuiltIn(void);        // what the library was built with, or NULL if it is not whole
// A directory with a content's ten files and nothing else, for tests. NULL: refused.
EHContent *EHContentOpen(const char *directory, char *why, size_t size);
void EHContentFree(EHContent *content);         // not for EHContentBuiltIn's
// For tests, of one that EHContentOpen gave: puts another FILE, requirements.json or vocabulary.json, in place of its own. It
// must have the file's shape, and no rule of it is checked, because no content has any presentation or entry yet.
int EHContentBeside(EHContent *content, const char *file, const char *bytes, size_t length, char *why, size_t size);
int64_t EHContentNumber(const EHContent *content);                              // C
const EHJSON *EHContentFile(const EHContent *content, const char *name);        // the seven that are read
const EHJSON *EHContentRow(const EHContent *content, const char *version);      // of the defaults table, or NULL
const char *EHContentPreferenceClass(const EHContent *content, const char *name);   // NULL for a name it lacks
const EHJSON *EHContentRequirements(const EHContent *content);  // requirements.json, whose floor is the runtime's own
// An entry of the inventory, or NULL. Its status for VERSION is NULL where the version is outside its ranges.
const EHJSON *EHContentEntry(const EHContent *content, const char *id);
const char *EHContentStatus(const EHContent *content, const char *id, const char *version);
const EHJSON *EHContentVocabulary(const EHContent *content);   // the entries, by name
// The vocabulary's entry of that name, or NULL. One with `withdrawn` is still an entry.
const EHJSON *EHContentAdaptation(const EHContent *content, const char *name);
// spec: receiptlib.py, fits -- whether what ID, one of the inventory's, names runs in WORLD, one of the vocabulary's
int EHContentFits(const EHContent *content, const char *id, const char *world);
// spec: receiptlib.py, Content.known -- whether the content defines NAME, of a schema's SORT of names
int EHContentKnows(const EHContent *content, const char *sort, const char *name);

const EHJSON *EHNamed(const EHJSON *list, const char *name);    // the item whose "name" is NAME
int EHHas(const EHJSON *list, const char *string);              // whether the list has the string
int EHKeys(const EHJSON *object, const char *names);            // whether it has exactly these keys: "a b c", sorted
int EHIsSet(const EHJSON *list);                                // strings, sorted, none twice
int EHIsPrivileges(const char *item);           // spec: grammar.md "App-wide records" -- scheme-item
int EHIsVersion(const char *text);
int EHIsRanges(const EHJSON *list);             // spec: contentlib.check_ranges
int EHInRanges(const EHJSON *ranges, const char *version);
int EHSameMajor(const char *a, const char *b);                  // whether they have the same up to the first full stop
int EHVersionOrder(const char *a, const char *b);               // SemVer 2.0.0 precedence, of two versions
int EHEnforces(const EHJSON *class, const char *kind);          // with a fixture of each sort for that kind

void EHSHA256(const void *bytes, size_t length, char hex[65]);
// A regular file of at most LIMIT bytes, and not a symbolic link. free() it. NULL: refused.
char *EHReadFile(const char *path, size_t limit, size_t *length, char *why, size_t size);

typedef struct { const char *name; size_t length; const char *bytes; } EHEmbedded;
extern const EHEmbedded EHContentEmbedded[];    // embed-content.py writes both
extern const size_t EHContentEmbeddedCount;
#endif
