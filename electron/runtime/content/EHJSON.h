// spec: electron/content/grammar.md "The content's files" -- RFC 8785 JSON, for the content and the receipt, and plain
//       RFC 8259 JSON for what the host asks. Only the C library, so the loader can link it
#ifndef EHJSON_H
#define EHJSON_H
#include <stddef.h>
#include <stdint.h>

typedef struct EHJSON EHJSON;
typedef enum { EHJSONIsNull, EHJSONIsBoolean, EHJSONIsInteger, EHJSONIsNumber, EHJSONIsString, EHJSONIsArray,
               EHJSONIsObject } EHJSONType;

// spec: electron/content/grammar.md "The content's files" -- the reference reads any size and depth. These bounds are
//       this reader's, so that a file cannot make it use memory or stack without limit
#ifndef EHJSONTestBytes         // a test's build has lower ones, because a text at the limit takes about 400 MB
#define EHJSONTestBytes (64 << 20)
#define EHJSONTestValues (1 << 22)
#endif
enum { EHJSONMaxBytes = EHJSONTestBytes, EHJSONMaxValues = EHJSONTestValues, EHJSONMaxDepth = 64 };

// NULL: refused, and WHY says so. CANONICAL refuses all but the RFC 8785 form, and every number but the integers that a
// double holds exactly. A key given twice, text that is not UTF-8, a lone surrogate and a NUL refuse either way.
EHJSON *EHJSONParse(const char *bytes, size_t length, int canonical, char *why, size_t size);
void EHJSONFree(EHJSON *value);                 // only what EHJSONParse returned, and it frees everything in it
// RFC 8785, except that a number that is not such an integer keeps the text it came with. free() it. NULL: no memory.
char *EHJSONText(const EHJSON *value);

// Each of these takes any value, NULL too, and gives NULL or 0 for one of another type.
EHJSONType EHJSONTypeOf(const EHJSON *value);
const EHJSON *EHJSONMember(const EHJSON *object, const char *name);
size_t EHJSONCount(const EHJSON *value);        // an array's or an object's
const EHJSON *EHJSONFirst(const EHJSON *value); // an array's items in order, an object's by key
const EHJSON *EHJSONNext(const EHJSON *item);
const char *EHJSONKey(const EHJSON *member);
const char *EHJSONString(const EHJSON *value);
int64_t EHJSONInteger(const EHJSON *value);
int EHJSONIs(const EHJSON *value, int truth);   // whether it is the boolean TRUTH
int EHJSONSame(const EHJSON *a, const EHJSON *b);   // same type and value: false is not 0
// Marks a value that is not known. It is compared by its address: to every function here it is a null.
extern const EHJSON EHJSONUnread;
extern const EHJSON EHJSONNull, EHJSONFalse, EHJSONTrue, EHJSONEmptyString;

// JSON text in the making. FAILED: no memory, and TEXT is not whole.
typedef struct { char *text; size_t length, room; int failed; } EHText;
void EHTextAdd(EHText *to, const char *text);           // as it is
void EHTextString(EHText *to, const char *string);      // as a JSON string
void EHTextValue(EHText *to, const EHJSON *value);

// Writes a reason of at most SIZE bytes, whole UTF-8 and with no control character in it, and returns 0.
int EHRefused(char *why, size_t size, const char *format, ...) __attribute__((format(printf, 3, 4)));
#endif
