#include "EHSchema.h"
#include "EHReceipt.h"

#include <pthread.h>
#include <regex.h>
#include <stdio.h>
#include <string.h>
#ifdef __APPLE__
#include <xlocale.h>
#endif

enum { MaxFiles = 4, MaxPattern = 1000 };
static const EHJSON *files[MaxFiles];

static void parse(void) {
    for (size_t i = 0; i < EHProvisionalEmbeddedCount && i < MaxFiles; i++)
        files[i] = EHJSONParse(EHProvisionalEmbedded[i].bytes, EHProvisionalEmbedded[i].length, 0, NULL, 0);
}

const EHJSON *EHProvisional(const char *name) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, parse);
    for (size_t i = 0; i < EHProvisionalEmbeddedCount && i < MaxFiles; i++)
        if (!strcmp(EHProvisionalEmbedded[i].name, name)) return files[i];
    return NULL;
}

// The built-in content checks the inventory and doesn't keep it, because the acceptance has no use for it.
static const EHJSON *inventory;
static void parseInventory(void) {
    for (size_t i = 0; i < EHContentEmbeddedCount; i++)
        if (!strcmp(EHContentEmbedded[i].name, "inventory.json"))
            inventory = EHJSONParse(EHContentEmbedded[i].bytes, EHContentEmbedded[i].length, 1, NULL, 0);
}

static int hasMemberString(const EHJSON *list, const char *key, const char *want) {
    for (const EHJSON *i = EHJSONFirst(list); i; i = EHJSONNext(i)) {
        const char *is = EHJSONString(EHJSONMember(i, key));
        if (is && !strcmp(is, want)) return 1;
    }
    return 0;
}

// spec: electron/runtime-support/provisional/provisional.py, Content.known
static int isKnown(const char *sort, const char *name) {
    const EHContent *content = EHContentBuiltIn();
    if (!content || !sort || !name) return 0;
    if (!strcmp(sort, "creation")) return EHHas(EHJSONMember(EHContentFile(content, "constraints.json"), "creations"), name);
    if (!strcmp(sort, "app-record")) return EHJSONMember(EHJSONMember(EHContentFile(content, "constraints.json"), "app"), name) != NULL;
    if (!strcmp(sort, "class")) return hasMemberString(EHJSONMember(EHContentFile(content, "classes.json"), "classes"), "id", name);
    if (!strcmp(sort, "preference")) return strcmp(name, "session") && EHContentPreferenceClass(content, name);
    if (!strcmp(sort, "inventory-id")) {
        static pthread_once_t once = PTHREAD_ONCE_INIT;
        pthread_once(&once, parseInventory);
        return hasMemberString(EHJSONMember(inventory, "entries"), "id", name);
    }
    if (!strcmp(sort, "fuse")) return EHIsFuse(name);
    if (!strcmp(sort, "attribute")) {
        if (!strcmp(name, "webpreferences")) return 1;
        const EHJSON *versions = EHJSONMember(EHContentFile(content, "defaults-table.json"), "versions");
        for (const EHJSON *v = EHJSONFirst(versions); v; v = EHJSONNext(v))
            if (hasMemberString(EHJSONMember(EHJSONMember(v, "webview"), "attributes"), "name", name)) return 1;
    }
    return 0;
}

static int matches(const char *pattern, const char *text) {
    char whole[MaxPattern];
    regex_t r;
    int n = snprintf(whole, sizeof whole, "^(%s)$", pattern);
    if (n < 0 || (size_t)n >= sizeof whole) return 0;
#ifdef __APPLE__
    // platform: the core's AppKit may have set another locale, in which [a-z] could hold more; NULL is the C locale (xlocale(3))
    if (regcomp_l(&r, whole, REG_EXTENDED | REG_NOSUB, NULL)) return 0;
#else
    if (regcomp(&r, whole, REG_EXTENDED | REG_NOSUB)) return 0;
#endif
    int ok = !regexec(&r, text, 0, NULL, 0);
    regfree(&r);
    return ok;
}

static int within(const EHJSON *type, int64_t n) {
    const EHJSON *min = EHJSONMember(type, "min"), *max = EHJSONMember(type, "max");
    return EHJSONTypeOf(min) == EHJSONIsInteger && EHJSONTypeOf(max) == EHJSONIsInteger && n >= EHJSONInteger(min) && n <= EHJSONInteger(max);
}

// CHOSEN is the member that picked this type, which its fields don't list.
static int fits(const EHJSON *types, const char *name, const EHJSON *v, const char *chosen) {
    const EHJSON *type = name ? EHJSONMember(types, name) : NULL;
    const char *kind = EHJSONString(EHJSONMember(type, "type")), *text = EHJSONString(v);
    EHJSONType is = EHJSONTypeOf(v);
    if (!kind || !v) return 0;
    if (!strcmp(kind, "object")) {
        const EHJSON *fields = EHJSONMember(type, "fields");
        if (is != EHJSONIsObject) return 0;
        for (const EHJSON *m = EHJSONFirst(v); m; m = EHJSONNext(m))
            if (!(chosen && !strcmp(chosen, EHJSONKey(m))) && !EHJSONMember(fields, EHJSONKey(m))) return 0;
        for (const EHJSON *f = EHJSONFirst(fields); f; f = EHJSONNext(f)) {
            const EHJSON *m = EHJSONMember(v, EHJSONKey(f));
            if (!m ? !EHJSONIs(EHJSONMember(f, "required"), 0)
                   : !(EHJSONTypeOf(m) == EHJSONIsNull && EHJSONIs(EHJSONMember(f, "null"), 1)) &&
                         !fits(types, EHJSONString(EHJSONMember(f, "type")), m, NULL)) return 0;
        }
        return 1;
    }
    if (!strcmp(kind, "choice")) {
        const char *by = EHJSONString(EHJSONMember(type, "by")), *word = by ? EHJSONString(EHJSONMember(v, by)) : NULL;
        return word && fits(types, EHJSONString(EHJSONMember(EHJSONMember(type, "of"), word)), v, by);
    }
    if (!strcmp(kind, "either")) {
        const char *has = EHJSONString(EHJSONMember(type, "has"));
        return has && fits(types, EHJSONString(EHJSONMember(type, EHJSONMember(v, has) ? "then" : "else")), v, chosen);
    }
    if (!strcmp(kind, "array")) {
        const char *order = EHJSONString(EHJSONMember(type, "order")), *items = EHJSONString(EHJSONMember(type, "items")), *before = NULL;
        if (is != EHJSONIsArray || !within(type, (int64_t)EHJSONCount(v)) || !order || strcmp(order, "code-point")) return 0;
        for (const EHJSON *i = EHJSONFirst(v); i; i = EHJSONNext(i)) {
            const char *item = EHJSONString(i);
            if (!item || !fits(types, items, i, NULL) || (before && strcmp(before, item) >= 0)) return 0;
            before = item;
        }
        return 1;
    }
    if (!strcmp(kind, "string")) {
        const EHJSON *pattern = EHJSONMember(type, "pattern");
        return text && within(type, (int64_t)strlen(text)) && (!pattern || (EHJSONString(pattern) && matches(EHJSONString(pattern), text)));
    }
    if (!strcmp(kind, "word")) return text && EHHas(EHJSONMember(type, "of"), text);
    if (!strcmp(kind, "known")) return isKnown(EHJSONString(EHJSONMember(type, "of")), text);
    if (!strcmp(kind, "integer")) return is == EHJSONIsInteger && within(type, EHJSONInteger(v));
    return !strcmp(kind, "boolean") && is == EHJSONIsBoolean;
}

int EHFits(const EHJSON *schema, const char *type, const EHJSON *value) {
    return fits(EHJSONMember(schema, "types"), type ? type : EHJSONString(EHJSONMember(schema, "root")), value, NULL);
}
