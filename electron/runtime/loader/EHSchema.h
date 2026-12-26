// spec: electron/runtime-support/provisional/schemalib.py -- the language of the provisional schemas, for the types that an
//       observation's schema uses. It takes no other: a type it doesn't know fits nothing. PROVISIONAL, as the schemas are
#ifndef EHSCHEMA_H
#define EHSCHEMA_H
#include "EHContent.h"

// A file of electron/runtime-support/provisional that the library was built with. NULL: it isn't there, or isn't JSON.
const EHJSON *EHProvisional(const char *name);
// Whether the built-in content defines NAME, of the SORT that a schema calls "known". NULL is no name.
int EHIsKnown(const char *sort, const char *name);
// Whether VALUE is of TYPE, or of the schema's root if that is NULL. A name must be one that the built-in content defines.
int EHFits(const EHJSON *schema, const char *type, const EHJSON *value);

extern const EHEmbedded EHProvisionalEmbedded[];    // embed-content.py writes both
extern const size_t EHProvisionalEmbeddedCount;
#endif
