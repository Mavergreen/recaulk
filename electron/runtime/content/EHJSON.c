#include "EHJSON.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct EHJSON {
    EHJSONType type;
    int truth;
    int64_t integer;
    const char *text;           // a string's, or a number's that is not an integer
    size_t length;
    const char *key;            // where this is an object's member
    size_t keyLength;
    EHJSON *first, *next;
    size_t count;
};

const EHJSON EHJSONUnread = {.type = EHJSONIsNull}, EHJSONNull = {.type = EHJSONIsNull}, EHJSONFalse = {.type = EHJSONIsBoolean},
             EHJSONTrue = {.type = EHJSONIsBoolean, .truth = 1}, EHJSONEmptyString = {.type = EHJSONIsString, .text = ""};

enum { ChunkValues = 1024 };
typedef struct Chunk { struct Chunk *next; EHJSON values[ChunkValues]; } Chunk;

// What EHJSONParse returns is the first field, so EHJSONFree finds the rest.
typedef struct {
    EHJSON root;
    Chunk *chunks;
    size_t inChunk;
    char *strings;
} Document;

typedef struct {
    const char *at, *end;
    Document *document;
    char *string;               // where the next one goes
    size_t values;
    int canonical;
    char *why;
    size_t size;
} Parser;

int EHRefused(char *why, size_t size, const char *format, ...) {
    if (!why || !size) return 0;
    va_list arguments;
    va_start(arguments, format);
    int wrote = vsnprintf(why, size, format, arguments);
    va_end(arguments);
    if (wrote < 0) why[0] = 0;
    // "%.80s" and the buffer's end can both cut a character
    for (unsigned char *c = (unsigned char *)why; *c;) {
        size_t n = *c >= 0xf0 ? 4 : *c >= 0xe0 ? 3 : *c >= 0xc2 ? 2 : 1, got = 1;
        while (got < n && (c[got] & 0xc0) == 0x80) got++;
        // control characters, and the marks that turn text around or end a line: U+0080 to 9F, 061C, 200B to 200F, 2028 to
        // 202E and 2066 to 2069
        int mark = got == n && ((c[0] == 0xc2 && c[1] < 0xa0) || (c[0] == 0xd8 && c[1] == 0x9c) ||
                                (c[0] == 0xe2 && c[1] == 0x80 && ((c[2] >= 0x8b && c[2] <= 0x8f) || (c[2] >= 0xa8 && c[2] <= 0xae))) ||
                                (c[0] == 0xe2 && c[1] == 0x81 && c[2] >= 0xa6 && c[2] <= 0xa9));
        if (got < n || (n == 1 && (*c < 0x20 || *c >= 0x7f))) *c++ = '?';
        else if (mark) for (; n; n--) *c++ = '?';
        else c += n;
    }
    return 0;
}

static int refuse(Parser *p, const char *what) { return EHRefused(p->why, p->size, "not JSON that it reads: %s", what); }

static void space(Parser *p) {
    while (p->at < p->end && (*p->at == ' ' || *p->at == '\n' || *p->at == '\r' || *p->at == '\t')) p->at++;
}

static EHJSON *another(Parser *p) {
    Document *d = p->document;
    // the outermost is the document's own, and counts
    if (++p->values >= EHJSONMaxValues) { refuse(p, "too many values"); return NULL; }
    if (!d->chunks || d->inChunk == ChunkValues) {
        Chunk *chunk = malloc(sizeof *chunk);
        if (!chunk) { refuse(p, "no memory"); return NULL; }
        chunk->next = d->chunks;
        d->chunks = chunk;
        d->inChunk = 0;
    }
    EHJSON *value = &d->chunks->values[d->inChunk++];
    memset(value, 0, sizeof *value);
    return value;
}

static void put(Parser *p, uint32_t code) {
    unsigned char *to = (unsigned char *)p->string;
    if (code < 0x80) *to++ = (unsigned char)code;
    else if (code < 0x800) { *to++ = (unsigned char)(0xc0 | code >> 6); *to++ = (unsigned char)(0x80 | (code & 0x3f)); }
    else {
        if (code < 0x10000) *to++ = (unsigned char)(0xe0 | code >> 12);
        else { *to++ = (unsigned char)(0xf0 | code >> 18); *to++ = (unsigned char)(0x80 | (code >> 12 & 0x3f)); }
        *to++ = (unsigned char)(0x80 | (code >> 6 & 0x3f));
        *to++ = (unsigned char)(0x80 | (code & 0x3f));
    }
    p->string = (char *)to;
}

static int hex4(Parser *p, uint32_t *code) {
    if (p->end - p->at < 4) return refuse(p, "a \\u without four digits");
    *code = 0;
    for (int i = 0; i < 4; i++) {
        char c = *p->at++;
        uint32_t digit = c >= '0' && c <= '9' ? (uint32_t)(c - '0') : c >= 'a' && c <= 'f' ? (uint32_t)(c - 'a' + 10)
                       : c >= 'A' && c <= 'F' ? (uint32_t)(c - 'A' + 10) : 16;
        if (digit == 16) return refuse(p, "a \\u without four digits");
        *code = *code * 16 + digit;
    }
    return 1;
}

static int escape(Parser *p) {
    if (p->at == p->end) return refuse(p, "it ends in a string");
    char c = *p->at++;
    static const char from[] = "\"\\/bfnrt", to[] = "\"\\/\b\f\n\r\t";
    const char *simple = c ? strchr(from, c) : NULL;
    if (simple) { *p->string++ = to[simple - from]; return 1; }
    if (c != 'u') return refuse(p, "an unknown escape");
    uint32_t code, low;
    if (!hex4(p, &code)) return 0;
    if (!code) return refuse(p, "a NUL in a string");
    if (code >= 0xd800 && code < 0xe000) {
        if (code >= 0xdc00 || p->end - p->at < 6 || p->at[0] != '\\' || p->at[1] != 'u') return refuse(p, "a lone surrogate");
        p->at += 2;
        if (!hex4(p, &low)) return 0;
        if (low < 0xdc00 || low >= 0xe000) return refuse(p, "a lone surrogate");
        code = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
    }
    put(p, code);
    return 1;
}

static int utf8(Parser *p, unsigned char lead) {
    int more = lead >= 0xf0 ? 3 : lead >= 0xe0 ? 2 : 1;
    if (lead < 0xc2 || lead > 0xf4 || p->end - p->at < more) return refuse(p, "text that is not UTF-8");
    uint32_t code = lead & (0x3fu >> more);
    for (int i = 0; i < more; i++) {
        unsigned char c = (unsigned char)*p->at++;
        if ((c & 0xc0) != 0x80) return refuse(p, "text that is not UTF-8");
        code = code << 6 | (c & 0x3f);
    }
    if (code < (more == 3 ? 0x10000u : more == 2 ? 0x800u : 0x80u) || code > 0x10ffff || (code >= 0xd800 && code < 0xe000))
        return refuse(p, "text that is not UTF-8");
    put(p, code);
    return 1;
}

// The strings' block is as long as the source and one more. Decoded text is no longer than its source, and the quote or
// the character after a number leaves room for each NUL.
static int string(Parser *p, const char **text, size_t *length) {
    p->at++;
    char *start = p->string;
    for (;;) {
        if (p->at == p->end) return refuse(p, "it ends in a string");
        unsigned char c = (unsigned char)*p->at++;
        if (c == '"') break;
        if (c < 0x20) return refuse(p, "a control character in a string");
        if (c == '\\') { if (!escape(p)) return 0; }
        else if (c >= 0x80) { if (!utf8(p, c)) return 0; }
        else *p->string++ = (char)c;
    }
    *text = start;
    *length = (size_t)(p->string - start);
    *p->string++ = 0;
    return 1;
}

static int digits(Parser *p) {
    const char *start = p->at;
    while (p->at < p->end && *p->at >= '0' && *p->at <= '9') p->at++;
    return p->at > start;
}

static int number(Parser *p, EHJSON *value) {
    const char *start = p->at;
    int whole = 1, negative = *p->at == '-';
    p->at += negative;
    const char *first = p->at;
    if (!digits(p) || (*first == '0' && p->at - first > 1)) return refuse(p, "a number it cannot read");
    size_t count = (size_t)(p->at - first);
    if (p->at < p->end && *p->at == '.') {
        whole = 0;
        p->at++;
        if (!digits(p)) return refuse(p, "a number it cannot read");
    }
    if (p->at < p->end && (*p->at == 'e' || *p->at == 'E')) {
        whole = 0;
        p->at++;
        if (p->at < p->end && (*p->at == '+' || *p->at == '-')) p->at++;
        if (!digits(p)) return refuse(p, "a number it cannot read");
    }
    if (whole && count <= 16 && !(negative && *first == '0')) {
        int64_t n = 0;
        for (size_t i = 0; i < count; i++) n = n * 10 + (first[i] - '0');
        if (n <= 9007199254740991) {
            value->type = EHJSONIsInteger;
            value->integer = negative ? -n : n;
            return 1;
        }
    }
    if (p->canonical) return refuse(p, "a number that is not an integer a double holds exactly");
    value->type = EHJSONIsNumber;
    value->length = (size_t)(p->at - start);
    memcpy(p->string, start, value->length);
    value->text = p->string;
    p->string += value->length;
    *p->string++ = 0;
    return 1;
}

static int word(Parser *p, const char *text) {
    size_t n = strlen(text);
    if ((size_t)(p->end - p->at) < n || memcmp(p->at, text, n)) return refuse(p, "a word it does not know");
    p->at += n;
    return 1;
}

// spec: RFC 8785, 3.2.3 -- keys sort by their UTF-16 code units. That is UTF-8's order, but for the characters past
//       U+FFFF (a first byte from 0xf0), whose surrogates sort before U+E000 to U+FFFF (0xee and 0xef)
static int keyOrder(const EHJSON *a, const EHJSON *b) {
    size_t n = a->keyLength < b->keyLength ? a->keyLength : b->keyLength;
    for (size_t i = 0; i < n; i++) {
        unsigned char x = (unsigned char)a->key[i], y = (unsigned char)b->key[i];
        if (x == y) continue;
        if ((x >= 0xf0) != (y >= 0xf0) && x >= 0xee && y >= 0xee) return x >= 0xf0 ? -1 : 1;
        return x < y ? -1 : 1;
    }
    return a->keyLength == b->keyLength ? 0 : a->keyLength < b->keyLength ? -1 : 1;
}

// A merge sort of the list from the bottom up, so that hostile keys cost no more time or stack than others.
static EHJSON *sorted(EHJSON *list) {
    for (size_t width = 1;; width *= 2) {
        EHJSON *from = list, *head = NULL, **tail = &head;
        size_t merges = 0;
        while (from) {
            merges++;
            EHJSON *a = from, *b = from;
            size_t na = 0, nb = width;
            while (na < width && b) { b = b->next; na++; }
            while (na || (nb && b)) {
                EHJSON *take;
                if (na && (!nb || !b || keyOrder(a, b) <= 0)) { take = a; a = a->next; na--; }
                else { take = b; b = b->next; nb--; }
                *tail = take;
                tail = &take->next;
            }
            from = b;
        }
        *tail = NULL;
        list = head;
        if (merges <= 1) return list;
    }
}

static int parse(Parser *p, EHJSON *value, int depth) {
    space(p);
    if (p->at == p->end) return refuse(p, "it ends early");
    char open = *p->at;
    if (open == '"') { value->type = EHJSONIsString; return string(p, &value->text, &value->length); }
    if (open == '-' || (open >= '0' && open <= '9')) return number(p, value);
    if (open == 'n') return word(p, "null");
    if (open == 't' || open == 'f') {
        value->type = EHJSONIsBoolean;
        value->truth = open == 't';
        return word(p, open == 't' ? "true" : "false");
    }
    if (open != '[' && open != '{') return refuse(p, "a character it does not expect");
    if (depth == EHJSONMaxDepth) return refuse(p, "it is nested too deep");
    char close = open == '[' ? ']' : '}';
    value->type = open == '[' ? EHJSONIsArray : EHJSONIsObject;
    p->at++;
    space(p);
    if (p->at < p->end && *p->at == close) { p->at++; return 1; }
    for (EHJSON **tail = &value->first;;) {
        EHJSON *item = another(p);
        if (!item) return 0;
        if (open == '{') {
            space(p);
            if (p->at == p->end || *p->at != '"') return refuse(p, "an object without a key");
            if (!string(p, &item->key, &item->keyLength)) return 0;
            space(p);
            if (p->at == p->end || *p->at != ':') return refuse(p, "a key without a value");
            p->at++;
        }
        if (!parse(p, item, depth + 1)) return 0;
        *tail = item;
        tail = &item->next;
        value->count++;
        space(p);
        if (p->at == p->end) return refuse(p, "it ends early");
        char c = *p->at++;
        if (c == close) break;
        if (c != ',') return refuse(p, "two items without a comma");
    }
    if (open == '[') return 1;
    value->first = sorted(value->first);
    for (const EHJSON *m = value->first; m && m->next; m = m->next)
        if (!keyOrder(m, m->next)) return EHRefused(p->why, p->size, "a key appears twice: \"%.80s\"", m->key);
    return 1;
}

// Counts what the text needs, writes it, or compares it with what is there.
typedef struct { char *to; const char *same; size_t length, at; int differs; } Sink;

static void out(Sink *s, const char *bytes, size_t n) {
    if (s->to) memcpy(s->to + s->at, bytes, n);
    if (s->same && !s->differs) s->differs = n > s->length - s->at || memcmp(s->same + s->at, bytes, n) != 0;
    if (!s->differs) s->at += n;
}

static void outString(Sink *s, const char *text, size_t length) {
    out(s, "\"", 1);
    size_t plain = 0;
    for (size_t i = 0; i < length; i++) {
        unsigned char c = (unsigned char)text[i];
        if (c >= 0x20 && c != '"' && c != '\\') continue;
        static const char from[] = "\"\\\b\f\n\r\t", to[] = "\"\\bfnrt";
        char escaped[7] = "\\";
        const char *simple = c ? strchr(from, c) : NULL;
        if (simple) escaped[1] = to[simple - from];
        else snprintf(escaped, sizeof escaped, "\\u%04x", c);
        out(s, text + plain, i - plain);
        out(s, escaped, strlen(escaped));
        plain = i + 1;
    }
    out(s, text + plain, length - plain);
    out(s, "\"", 1);
}

static void emit(Sink *s, const EHJSON *value) {
    char number[24];
    switch (value->type) {
    case EHJSONIsNull: out(s, "null", 4); return;
    case EHJSONIsBoolean: out(s, value->truth ? "true" : "false", value->truth ? 4 : 5); return;
    case EHJSONIsInteger:
        snprintf(number, sizeof number, "%lld", (long long)value->integer);
        out(s, number, strlen(number));
        return;
    case EHJSONIsNumber: out(s, value->text, value->length); return;
    case EHJSONIsString: outString(s, value->text, value->length); return;
    case EHJSONIsArray:
    case EHJSONIsObject: break;
    }
    int object = value->type == EHJSONIsObject;
    out(s, object ? "{" : "[", 1);
    for (const EHJSON *item = value->first; item; item = item->next) {
        if (item != value->first) out(s, ",", 1);
        if (object) { outString(s, item->key, item->keyLength); out(s, ":", 1); }
        emit(s, item);
    }
    out(s, object ? "}" : "]", 1);
}

EHJSON *EHJSONParse(const char *bytes, size_t length, int canonical, char *why, size_t size) {
    if (why && size) why[0] = 0;
    if (!bytes || length > EHJSONMaxBytes) { EHRefused(why, size, "not JSON that it reads: it is too long"); return NULL; }
    Document *document = calloc(1, sizeof *document);
    char *strings = document ? malloc(length + 1) : NULL;
    if (!strings) { free(document); EHRefused(why, size, "not JSON that it reads: no memory"); return NULL; }
    document->strings = strings;
    Parser p = {.at = bytes, .end = bytes + length, .document = document, .string = strings, .canonical = canonical,
                .why = why, .size = size};
    int ok = parse(&p, &document->root, 0);
    if (ok) {
        space(&p);
        if (p.at != p.end) ok = refuse(&p, "something after its end");
    }
    if (ok && canonical) {
        Sink s = {.same = bytes, .length = length};
        emit(&s, &document->root);
        if (s.differs || s.at != length) ok = EHRefused(why, size, "not in RFC 8785 canonical form");
    }
    if (ok) return &document->root;
    EHJSONFree(&document->root);
    return NULL;
}

void EHJSONFree(EHJSON *value) {
    if (!value) return;
    Document *document = (Document *)(void *)value;
    while (document->chunks) {
        Chunk *next = document->chunks->next;
        free(document->chunks);
        document->chunks = next;
    }
    free(document->strings);
    free(document);
}

char *EHJSONText(const EHJSON *value) {
    if (!value) return NULL;
    Sink measure = {0};
    emit(&measure, value);
    Sink s = {.to = malloc(measure.at + 1)};
    if (!s.to) return NULL;
    emit(&s, value);
    s.to[s.at] = 0;
    return s.to;
}

EHJSONType EHJSONTypeOf(const EHJSON *value) { return value ? value->type : EHJSONIsNull; }

const EHJSON *EHJSONMember(const EHJSON *object, const char *name) {
    if (!object || object->type != EHJSONIsObject) return NULL;
    for (const EHJSON *m = object->first; m; m = m->next)
        if (!strcmp(m->key, name)) return m;
    return NULL;
}

size_t EHJSONCount(const EHJSON *value) { return value ? value->count : 0; }
const EHJSON *EHJSONFirst(const EHJSON *value) { return value ? value->first : NULL; }
const EHJSON *EHJSONNext(const EHJSON *item) { return item ? item->next : NULL; }
const char *EHJSONKey(const EHJSON *member) { return member ? member->key : NULL; }
const char *EHJSONString(const EHJSON *value) { return value && value->type == EHJSONIsString ? value->text : NULL; }
int64_t EHJSONInteger(const EHJSON *value) { return value && value->type == EHJSONIsInteger ? value->integer : 0; }
int EHJSONIs(const EHJSON *value, int truth) {
    return value && value->type == EHJSONIsBoolean && value->truth == !!truth;
}

int EHJSONSame(const EHJSON *a, const EHJSON *b) {
    if (!a || !b || a->type != b->type || a->count != b->count) return 0;
    switch (a->type) {
    case EHJSONIsNull: return 1;
    case EHJSONIsBoolean: return a->truth == b->truth;
    case EHJSONIsInteger: return a->integer == b->integer;
    case EHJSONIsNumber:
    case EHJSONIsString: return a->length == b->length && !memcmp(a->text, b->text, a->length);
    case EHJSONIsArray:
    case EHJSONIsObject: break;
    }
    const EHJSON *x = a->first, *y = b->first;
    for (; x && y; x = x->next, y = y->next)
        if ((a->type == EHJSONIsObject && strcmp(x->key, y->key)) || !EHJSONSame(x, y)) return 0;
    return 1;
}

static void add(EHText *to, const char *bytes, size_t n) {
    if (to->failed) return;
    if (n >= to->room - to->length) {
        size_t room = (to->length + n + 1) * 2;
        char *text = room > n ? realloc(to->text, room) : NULL;
        if (!text) { to->failed = 1; return; }
        to->text = text;
        to->room = room;
    }
    memcpy(to->text + to->length, bytes, n);
    to->length += n;
    to->text[to->length] = 0;
}

void EHTextAdd(EHText *to, const char *text) { add(to, text, strlen(text)); }

void EHTextValue(EHText *to, const EHJSON *value) {
    char *text = EHJSONText(value);
    if (text) add(to, text, strlen(text));
    else to->failed = 1;
    free(text);
}

void EHTextString(EHText *to, const char *string) {
    EHJSON value = {.type = EHJSONIsString, .text = string, .length = strlen(string)};
    EHTextValue(to, &value);
}
