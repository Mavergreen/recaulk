#include "EHShape.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Where a value is, for the reason: a member's name, or an item's number.
typedef struct Where { const struct Where *up; const char *name; size_t number; } Where;
typedef struct { const EHSchema *schema; const EHContent *content; char *why; size_t size; } Check;

static void place(const Where *w, char *out, size_t size) {
    if (!w) return;
    place(w->up, out, size);
    size_t n = strlen(out);
    if (w->name) snprintf(out + n, size - n, "%s%.80s", n ? "." : "", w->name);
    else snprintf(out + n, size - n, "[%zu]", w->number);
}

static int wrong(const Check *c, const Where *w, const char *format, ...) __attribute__((format(printf, 3, 4)));
static int wrong(const Check *c, const Where *w, const char *format, ...) {
    char at[300] = "", what[300];
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(what, sizeof what, format, arguments);
    va_end(arguments);
    place(w, at, sizeof at);
    return EHRefused(c->why, c->size, "%s %s", at[0] ? at : "the document", what);
}

static const char *atomEnd(const char *p) {
    if (*p == '\\') return p + 2;
    if (*p == '[') return strchr(p + 1 + (p[1] == '^') + 1, ']') + 1;
    if (*p != '(') return p + 1;
    for (p++; *p != ')';) p = atomEnd(p);
    return p + 1;
}

static const char *sides(const char *p, const char *end, const char *s);

static const char *atom(const char *p, const char *end, const char *s) {
    if (*p == '(') return sides(p + 1, end - 1, s);
    if (!*s) return NULL;
    if (*p == '.') return *s == '\n' ? NULL : s + 1;     // as Python's re has it
    if (*p == '\\') return *s == p[1] ? s + 1 : NULL;
    if (*p != '[') return *s == *p ? s + 1 : NULL;
    int not = p[1] == '^', in = 0;
    unsigned char c = (unsigned char)*s;
    for (const char *k = p + 1 + not; k < end - 1; k++) {
        unsigned char from = (unsigned char)*k, to = from;
        if (k[1] == '-' && k + 2 < end - 1) { to = (unsigned char)k[2]; k += 2; }
        in |= c >= from && c <= to;
    }
    return in != not ? s + 1 : NULL;
}

static const char *sequence(const char *p, const char *end, const char *s) {
    while (p < end) {
        const char *of = atomEnd(p), *after = of;
        size_t min = 1, max = 1, n = 0;
        if (after < end && *after == '{') {
            char *close;
            min = max = strtoul(after + 1, &close, 10);
            after = close + 1;
        } else if (after < end && strchr("*+?", *after)) {
            min = *after == '+';
            max = *after == '?' ? 1 : SIZE_MAX;
            after++;
        }
        for (const char *t; n < max && (t = atom(p, of, s)) && t > s; n++) s = t;
        if (n < min) return NULL;
        p = after;
    }
    return s;
}

static const char *sides(const char *p, const char *end, const char *s) {
    for (;;) {
        const char *bar = p;
        while (bar < end && *bar != '|') bar = atomEnd(bar);
        const char *t = sequence(p, bar, s);
        if (t || bar == end) return t;
        p = bar + 1;
    }
}

int EHShapeMatches(const char *pattern, const char *text) {
    const char *end = sides(pattern, pattern + strlen(pattern), text);
    return end && !*end;
}

static int isPath(const EHShapeType *t, const char *text) {
    size_t first = strcspn(text, "/");
    if (*t->text && (first != strlen(t->text) || strncmp(text, t->text, first) || !text[first])) return 0;
    for (const char *at = text;; at++) {
        size_t n = strcspn(at, "/");
        if (!n || (n == 1 && at[0] == '.') || (n == 2 && at[0] == '.' && at[1] == '.')) return 0;
        at += n;
        if (!*at) return 1;
    }
}

static int scalar(const Check *c, const EHShapeType *t, const EHJSON *v, const Where *w) {
    EHJSONType is = EHJSONTypeOf(v);
    unsigned kind = is == EHJSONIsBoolean ? EHShapeTakesBoolean : is == EHJSONIsInteger ? EHShapeTakesInteger
                  : is == EHJSONIsString ? EHShapeTakesString : 0;
    if (!(t->first & kind)) return wrong(c, w, "is of a type it can't have");
    return is != EHJSONIsString || strlen(EHJSONString(v)) <= (size_t)t->max || wrong(c, w, "is too long");
}

// spec: schemalib._ordered -- UTF-8's byte order is the code points'
static int inOrder(const Check *c, const char *order, const EHJSON *list, const Where *w) {
    if (!strcmp(order, "kept")) return 1;
    int asText = !strcmp(order, "json-text"), ok = 1, memory = 1;
    char *before = NULL;
    const char *was = NULL;
    for (const EHJSON *i = EHJSONFirst(list); ok && i; i = EHJSONNext(i)) {
        char *text = asText ? EHJSONText(i) : NULL;
        const char *is = asText ? text : EHJSONString(strncmp(order, "by:", 3) ? i : EHJSONMember(i, order + 3));
        memory = !asText || text;
        ok = is && (!was || strcmp(was, is) < 0);
        free(before);
        before = text;
        was = is;
    }
    free(before);
    return ok || (memory ? wrong(c, w, "is not sorted, or has one twice (%s)", order) : wrong(c, w, "can't be read: no memory"));
}

// CHOSEN is the member that picked this type, which the type's fields don't have.
static int check(const Check *c, unsigned type, const EHJSON *v, const char *chosen, const Where *w) {
    const EHShapeType *t = &c->schema->types[type];
    EHJSONType is = EHJSONTypeOf(v);
    const char *text = EHJSONString(v);
    if (t->kind <= EHShapeMap && is != EHJSONIsObject) return wrong(c, w, "is not an object");
    switch (t->kind) {
    case EHShapeObject: {
        const EHJSON *m = EHJSONFirst(v);
        for (size_t f = 0; f < t->count || m;) {
            if (m && chosen && !strcmp(EHJSONKey(m), chosen)) { m = EHJSONNext(m); continue; }
            // both are sorted, and the schema's names are ASCII
            int order = !m ? -1 : f == t->count ? 1 : strcmp(t->fields[f].name, EHJSONKey(m));
            const EHShapeField *field = f < t->count ? &t->fields[f] : NULL;
            Where in = {.up = w, .name = order > 0 ? EHJSONKey(m) : field->name};
            if (order > 0) return wrong(c, &in, "is a field it does not know");
            if (order < 0) {
                if (field->required) return wrong(c, &in, "is missing");
            } else {
                if (!(field->null && EHJSONTypeOf(m) == EHJSONIsNull) && !check(c, field->type, m, NULL, &in)) return 0;
                m = EHJSONNext(m);
            }
            f++;
        }
        return 1;
    }
    case EHShapeChoice: {
        const char *word = EHJSONString(EHJSONMember(v, t->text));
        Where in = {.up = w, .name = t->text};
        for (size_t i = 0; word && i < t->count; i++) if (!strcmp(t->fields[i].name, word)) return check(c, t->fields[i].type, v, t->text, w);
        return word ? wrong(c, &in, "is \"%.64s\", which it can't be", word) : wrong(c, &in, "is missing, or is no word");
    }
    case EHShapeEither:
        return check(c, EHJSONMember(v, t->text) ? t->first : t->second, v, chosen, w);
    case EHShapeMap:
        if ((int64_t)EHJSONCount(v) < t->min || (int64_t)EHJSONCount(v) > t->max) return wrong(c, w, "has %zu members", EHJSONCount(v));
        for (const EHJSON *m = EHJSONFirst(v); m; m = EHJSONNext(m)) {
            Where in = {.up = w, .name = EHJSONKey(m)};
            const char *sort = c->schema->types[t->first].text;
            if (!EHContentKnows(c->content, sort, EHJSONKey(m))) return wrong(c, &in, "is no %s of the content", sort);
            if (!check(c, t->second, m, NULL, &in)) return 0;
        }
        return 1;
    case EHShapeArray: {
        if (is != EHJSONIsArray) return wrong(c, w, "is not an array");
        if ((int64_t)EHJSONCount(v) < t->min || (int64_t)EHJSONCount(v) > t->max)
            return wrong(c, w, "has %zu items, not %lld to %lld", EHJSONCount(v), (long long)t->min, (long long)t->max);
        Where in = {.up = w};
        for (const EHJSON *i = EHJSONFirst(v); i; i = EHJSONNext(i), in.number++) if (!check(c, t->first, i, NULL, &in)) return 0;
        return inOrder(c, t->text, v, w);
    }
    case EHShapeString:
        if (!text) return wrong(c, w, "is not a string");
        if (strlen(text) < (size_t)t->min || strlen(text) > (size_t)t->max)
            return wrong(c, w, "has %zu bytes, not %lld to %lld", strlen(text), (long long)t->min, (long long)t->max);
        return !t->text || EHShapeMatches(t->text, text) || wrong(c, w, "is \"%.64s\", which is not of the form %.100s", text, t->text);
    case EHShapePath:
        if (!text) return wrong(c, w, "is not a string");
        if (!*text || strlen(text) > (size_t)t->max) return wrong(c, w, "has %zu bytes, not 1 to %lld", strlen(text), (long long)t->max);
        return isPath(t, text) || wrong(c, w, "is \"%.64s\", which is no plain path%s%s", text, *t->text ? " in " : "", t->text);
    case EHShapeWord:
        for (size_t i = 0; text && i < t->count; i++) if (!strcmp(t->words[i], text)) return 1;
        return wrong(c, w, "is \"%.64s\", which it can't be", text ? text : "no word");
    case EHShapeKnown:
        return (text && EHContentKnows(c->content, t->text, text)) || wrong(c, w, "is \"%.64s\", which is no %s of the content", text ? text : "no word", t->text);
    case EHShapeScalar:
        if (is != EHJSONIsArray || !(t->first & EHShapeTakesSeveral)) return scalar(c, t, v, w);
        if (EHJSONCount(v) < 2) return wrong(c, w, "is an array of fewer than two values");
        for (const EHJSON *i = EHJSONFirst(v); i; i = EHJSONNext(i)) if (EHJSONTypeOf(i) != EHJSONIsNull && !scalar(c, t, i, w)) return 0;
        return inOrder(c, "json-text", v, w);
    case EHShapeRanges:
        return (EHIsRanges(v) && (int64_t)EHJSONCount(v) <= t->max) || wrong(c, w, "is not a list of version ranges");
    case EHShapeInteger:
        return (is == EHJSONIsInteger && EHJSONInteger(v) >= t->min && EHJSONInteger(v) <= t->max) ||
               wrong(c, w, "is not a whole number from %lld to %lld", (long long)t->min, (long long)t->max);
    case EHShapeBoolean:
        return is == EHJSONIsBoolean || wrong(c, w, "is not a boolean");
    }
    return wrong(c, w, "is of a type that this reader does not know");
}

int EHShapeIs(const EHSchema *schema, const EHJSON *value, const EHContent *content, char *why, size_t size) {
    Check c = {.schema = schema, .content = content, .why = why, .size = size};
    return check(&c, schema->root, value, NULL, NULL);
}

static int fits(const EHSchema *schema, const EHJSON *value, int64_t depth, int64_t *values) {
    if (depth > schema->depth || ++*values > schema->values) return 0;
    for (const EHJSON *i = EHJSONFirst(value); i; i = EHJSONNext(i)) if (!fits(schema, i, depth + 1, values)) return 0;
    return 1;
}

int EHShapeFits(const EHSchema *schema, const EHJSON *value) {
    int64_t values = 0;
    return fits(schema, value, 1, &values);
}
