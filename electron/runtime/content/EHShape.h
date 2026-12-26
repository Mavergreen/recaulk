// spec: electron/runtime-support/provisional/schemalib.py -- whether a value is what a schema says, by the tables that
//       embed-schema.py makes from the schema itself. PROVISIONAL, as the schemas are
#ifndef EHSHAPE_H
#define EHSHAPE_H
#include "EHContent.h"

typedef enum { EHShapeObject, EHShapeChoice, EHShapeEither, EHShapeMap, EHShapeArray, EHShapeString, EHShapePath, EHShapeWord,
               EHShapeKnown, EHShapeScalar, EHShapeRanges, EHShapeInteger, EHShapeBoolean } EHShapeKind;
enum { EHShapeTakesBoolean = 1, EHShapeTakesInteger = 2, EHShapeTakesString = 4, EHShapeTakesSeveral = 8 };

typedef struct { const char *name; unsigned type; int required, null; } EHShapeField;   // or a choice's word and its type
typedef struct {
    EHShapeKind kind;
    int64_t min, max;
    const char *text;               // choice: by. either: has. array: order. string: pattern. path: under. known: of
    const EHShapeField *fields;     // by name
    const char *const *words;
    size_t count;                   // of either
    unsigned first, second;         // either: then, else. map: keys, values. array: items. scalar: what it takes
} EHShapeType;
struct EHSchema {
    const EHShapeType *types;
    unsigned root;
    int64_t bytes, depth, values;   // its limits
};

extern const EHSchema EHReceiptSchema, EHRequirementsSchema;    // embed-schema.py writes them

// A name must be one that CONTENT defines. 0: refused, and WHY names the field.
int EHShapeIs(const EHSchema *schema, const EHJSON *value, const EHContent *content, char *why, size_t size);
int EHShapeFits(const EHSchema *schema, const EHJSON *value);   // whether it is within the depth and the number of values
// Whether PATTERN, an extended regular expression, matches the whole text. For the schemas' own patterns, each of which can
// be matched without going back: a "|" takes the first side that fits, and a repeat takes all it can.
int EHShapeMatches(const char *pattern, const char *text);
#endif
