// spec: electron/content/grammar.md "The content's files" -- one content, I = 1 and some C, checked and then read-only
#ifndef EHCONTENT_H
#define EHCONTENT_H
#include "EHJSON.h"

// spec: electron/content/grammar.md "What I = 1 freezes" -- the one interface this reader knows
enum { EHInterface = 1, EHMaxPreferences = 128, EHMaxClassId = 63 };

typedef struct EHContent EHContent;

const EHContent *EHContentBuiltIn(void);        // what the library was built with, or NULL if it is not whole
// A directory with a content's eight files and nothing else, for tests. NULL: refused.
EHContent *EHContentOpen(const char *directory, char *why, size_t size);
void EHContentFree(EHContent *content);         // not for EHContentBuiltIn's
int64_t EHContentNumber(const EHContent *content);                              // C
const EHJSON *EHContentFile(const EHContent *content, const char *name);        // the four the acceptance reads
const EHJSON *EHContentRow(const EHContent *content, const char *version);      // of the defaults table, or NULL
const char *EHContentPreferenceClass(const EHContent *content, const char *name);   // NULL for a name it lacks

const EHJSON *EHNamed(const EHJSON *list, const char *name);    // the item whose "name" is NAME
int EHHas(const EHJSON *list, const char *string);              // whether the list has the string
int EHKeys(const EHJSON *object, const char *names);            // whether it has exactly these keys: "a b c", sorted
int EHIsSet(const EHJSON *list);                                // strings, sorted, none twice
int EHIsPrivileges(const char *item);           // spec: grammar.md "App-wide records" -- scheme-item
int EHIsVersion(const char *text);
int EHVersionOrder(const char *a, const char *b);               // SemVer 2.0.0 precedence, of two versions
int EHEnforces(const EHJSON *class, const char *kind);          // with a fixture of each sort for that kind

void EHSHA256(const void *bytes, size_t length, char hex[65]);
// A regular file of at most LIMIT bytes, and not a symbolic link. free() it. NULL: refused.
char *EHReadFile(const char *path, size_t limit, size_t *length, char *why, size_t size);

typedef struct { const char *name; size_t length; const char *bytes; } EHEmbedded;
extern const EHEmbedded EHContentEmbedded[];    // embed-content.py writes both
extern const size_t EHContentEmbeddedCount;
#endif
