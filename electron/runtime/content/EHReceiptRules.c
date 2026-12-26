#include "EHReceiptRules.h"
#include "EHNames.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { const EHReceipt *receipt; const EHJSON *root; const EHContent *content; const char *version; } Reading;

static int is(const char *a, const char *b) { return a && b && !strcmp(a, b); }
static int isNull(const EHJSON *v) { return EHJSONTypeOf(v) == EHJSONIsNull; }

enum { MaxCombinations = 4096 };

#define EACH(item, list) for (const EHJSON *item = EHJSONFirst(list); item; item = EHJSONNext(item))

static const EHJSON *appRecords(const Reading *r) { return EHAt(EHAt(r->root, F(receipt, "configurations")), F(configurations, "app")); }
static const EHJSON *creations(const Reading *r) { return EHReceiptCreations(r->receipt); }
static const EHJSON *outputs(const Reading *r) { return EHAt(EHAt(r->root, F(receipt, "files")), F(files, "outputs")); }

// Each value that a recorded one may have. Start with NULL; an unresolved one has none.
static const EHJSON *several(const EHJSON *record, const EHJSON *before) {
    const EHJSON *v = EHAt(record, F(setting, "value"));
    if (EHJSONTypeOf(v) == EHJSONIsArray) return before ? EHJSONNext(before) : EHJSONFirst(v);
    return before || is(EHTextAt(record, F(setting, "provenance")), "unresolved") ? NULL : v;
}

static int fuses(const Reading *r, char *why, size_t size) {
    const EHJSON *items = EHAt(EHAt(r->root, F(receipt, "input")), F(input, "fuses"));
    if (!EHJSONSame(items, EHAt(EHAt(appRecords(r), F(app-records, "fuses")), F(fuses-record, "value"))))
        return EHRefused(why, size, "the input's and the configurations' differ");
    if (!EHIsVersion(r->version)) return EHRefused(why, size, "%.64s is not a version", r->version);
    return EHFusesAre(items, r->version, why, size);
}

static int environment(const Reading *r, char *why, size_t size) {
    const char *said = EHTextAt(EHAt(r->root, F(receipt, "environment")), F(environment, "process.versions.electron"));
    return is(said, r->version) || EHRefused(why, size, "it presents Electron %.64s, and the original has %.64s", said, r->version);
}

// A flag, a handler or an attribute.
static int isRead(const char *name, const EHJSON *record, char *why, size_t size) {
    const char *word = EHTextAt(record, F(handler, "provenance"));
    return is(word, "explicit") != isNull(EHAt(record, F(handler, "value"))) ||
           EHRefused(why, size, "%s is recorded as %s, and its value says otherwise", name, word);
}

static int provenance(const Reading *r, char *why, size_t size) {
    char own[80];
    snprintf(own, sizeof own, "default(%s)", r->version);
    EACH(x, appRecords(r)) {
        const char *n = EHJSONKey(x);
        if (strcmp(n, F(app-records, "fuses")) && strcmp(n, F(app-records, "scheme_privileges")) && strcmp(n, F(app-records, "switches")) &&
            !isRead(n, x, why, size)) return 0;
    }
    EACH(c, creations(r)) {
        EACH(h, EHAt(c, F(page-creation, "handlers"))) if (!isRead(EHJSONKey(h), h, why, size)) return 0;
        EACH(a, EHAt(c, F(guest-creation, "attributes"))) if (!isRead(EHJSONKey(a), a, why, size)) return 0;
        EACH(x, EHAt(c, F(page-creation, "values"))) {
            const char *word = EHTextAt(x, F(setting, "provenance")), *n = EHJSONKey(x);
            const EHJSON *v = EHAt(x, F(setting, "value"));
            int table = !strncmp(word, "default(", 8), unread = is(word, "unresolved");
            if (table && strcmp(word, own)) return EHRefused(why, size, "%s is recorded as %s, and the original is Electron %s", n, word, r->version);
            if (EHJSONTypeOf(v) == EHJSONIsArray && (table || unread)) return EHRefused(why, size, "%s has several values, and is %s", n, word);
            if (unread && !isNull(v)) return EHRefused(why, size, "%s is unresolved, and has a value", n);
        }
    }
    const EHJSON *switches = EHAt(appRecords(r), F(app-records, "switches"));
    if (is(EHTextAt(switches, F(switches-record, "provenance")), "enforced")) return 1;
    EACH(i, EHAt(switches, F(switches-record, "value")))
        if (!strchr(EHJSONString(i), '=')) return EHRefused(why, size, "the switch %.64s has a value that nobody read, and switches are explicit", EHJSONString(i));
    return 1;
}

// spec: receiptlib.py, _nullable -- what the row can itself decide to be null
static int isNullable(const EHJSON *preference, const char *name) {
    if (!strcmp(name, "preload")) return 1;
    if (!strcmp(name, "partition")) return 0;
    EACH(w, EHJSONMember(preference, "when")) if (isNull(EHJSONMember(w, "default"))) return 1;
    return isNull(EHJSONMember(preference, "default"));
}

static int attributes(const EHJSON *row, const EHJSON *recorded, char *why, size_t size) {
    const EHJSON *all = EHJSONMember(EHJSONMember(row, "webview"), "attributes");
    EACH(a, all) if (!EHAt(recorded, EHJSONString(EHJSONMember(a, "name"))))
        return EHRefused(why, size, "a webview lacks the attribute %s", EHJSONString(EHJSONMember(a, "name")));
    if (!EHAt(recorded, "webpreferences")) return EHRefused(why, size, "a webview lacks the attribute webpreferences");
    EACH(x, recorded) {
        const EHJSON *a = EHNamed(all, EHJSONKey(x));
        if (!a && strcmp(EHJSONKey(x), "webpreferences")) return EHRefused(why, size, "a webview of this version has no attribute %s", EHJSONKey(x));
        const char *kind = EHJSONString(EHJSONMember(a, "value"));
        EHJSONType type = is(kind, "flag") || is(kind, "inverted-flag") ? EHJSONIsBoolean : EHJSONIsString;
        for (const EHJSON *v = NULL; (v = several(x, v));) {
            if (!isNull(v) && EHJSONTypeOf(v) != type) return EHRefused(why, size, "the attribute %s has a value of another type", EHJSONKey(x));
            // one that a page sets to nothing is absent, which is recorded as null
            if (EHJSONIs(v, 0) || is(EHJSONString(v), "")) return EHRefused(why, size, "the attribute %s is recorded as there, with a value that means absent", EHJSONKey(x));
        }
    }
    return 1;
}

// spec: receipt-schema.json, rule records -- what the runtime may have to try at launch. The defaults count too
static int isFew(const EHJSON *creation) {
    const EHJSON *parts[] = {EHAt(creation, F(page-creation, "values")), EHAt(creation, F(page-creation, "handlers"))};
    size_t product = 1;
    for (int i = 0; i < 2; i++) EACH(x, parts[i]) {
        const EHJSON *v = EHAt(x, F(setting, "value"));
        if (EHJSONTypeOf(v) == EHJSONIsArray && (product *= EHJSONCount(v)) > MaxCombinations) return 0;
    }
    return 1;
}

static int records(const Reading *r, char *why, size_t size) {
    // spec: grammar.md "The recorded set", rule 7 -- frozen for I = 1
    static const char *const must[] = {"partition", "preload", "webviewTag", "sandbox", "contextIsolation", "webSecurity",
        "allowRunningInsecureContent", "nodeIntegration", "nodeIntegrationInSubFrames", "nodeIntegrationInWorker"};
    const EHJSON *row = EHContentRow(r->content, r->version), *here = EHJSONMember(row, "preferences");
    if (!row) return EHRefused(why, size, "the defaults table does not cover Electron %.64s", r->version);
    EACH(i, EHAt(EHAt(appRecords(r), F(app-records, "scheme_privileges")), F(privileges-record, "value")))
        if (!EHIsPrivileges(EHJSONString(i))) return EHRefused(why, size, "%.64s is not a scheme's privileges", EHJSONString(i));
    EACH(c, creations(r)) {
        const char *kind = EHTextAt(c, F(creation, "kind"));
        const EHJSON *values = EHAt(c, F(page-creation, "values"));
        for (size_t i = 0; i < sizeof must / sizeof *must; i++) {
            const char *class = EHContentPreferenceClass(r->content, must[i]);
            if (class && strcmp(class, "inert") && EHNamed(here, must[i]) && !EHAt(values, must[i]))
                return EHRefused(why, size, "a %s lacks %s", kind, must[i]);
        }
        EACH(x, values) {
            const char *n = EHJSONKey(x);
            const EHJSON *p = EHNamed(here, n), *types = EHJSONMember(p, "types");
            if (!p) continue;
            EACH(t, types) if (strcmp(EHJSONString(t), "boolean") && strcmp(EHJSONString(t), "string"))
                return EHRefused(why, size, "%s may be more than a boolean or a string, so it is never recorded", n);
            for (const EHJSON *v = NULL; (v = several(x, v));)
                if (isNull(v) ? !isNullable(p, n) : !EHHas(types, EHJSONTypeOf(v) == EHJSONIsBoolean ? "boolean" : "string"))
                    return EHRefused(why, size, "%s is recorded as a value that Electron %s can't give it", n, r->version);
        }
        if (!isFew(c)) return EHRefused(why, size, "a %s has more than %d combinations of values", kind, MaxCombinations);
        if (is(kind, "webview") && !attributes(row, EHAt(c, F(guest-creation, "attributes")), why, size)) return 0;
    }
    return 1;
}

// spec: receipt-schema.json, rule paths -- the converted bundle's files as its disk has them
enum { MaxPath = 1023, MaxLinks = 32, MaxFollowed = (MaxLinks + 2) * (MaxPath + 1) };
typedef struct { const EHJSON *output; const char *path, *state; uint16_t *key, *name; size_t length, nameLength; } Output;
typedef struct {
    Output *all, **byKey, **byName; // by path, by its folded path, and by what a creation compares
    size_t count;
    uint16_t *units;                // the folded path of what EHFollow found
    size_t *ends, names;            // where each of its names ends
    struct { const char *spelled; size_t length; } roots[3];   // of the payload: a path, and how much of it is the root's
} Disk;

static const char *const Roots[] = {"app", "app.asar", "app.asar.unpacked"};

static int keyOrder(const uint16_t *a, size_t m, const uint16_t *b, size_t n) {
    for (size_t i = 0; i < m && i < n; i++) if (a[i] != b[i]) return a[i] < b[i] ? -1 : 1;
    return m == n ? 0 : m < n ? -1 : 1;
}

static int byKey(const void *a, const void *b) {
    const Output *x = *(Output *const *)a, *y = *(Output *const *)b;
    return keyOrder(x->key, x->length, y->key, y->length);
}

static int byName(const void *a, const void *b) {
    const Output *x = *(Output *const *)a, *y = *(Output *const *)b;
    return keyOrder(x->name, x->nameLength, y->name, y->nameLength);
}

static const Output *withKey(const Disk *d, const uint16_t *key, size_t length) {
    for (size_t low = 0, high = d->count; low < high;) {
        size_t middle = (low + high) / 2;
        int order = keyOrder(key, length, d->byKey[middle]->key, d->byKey[middle]->length);
        if (!order) return d->byKey[middle];
        if (order < 0) high = middle;
        else low = middle + 1;
    }
    return NULL;
}

static const Output *atPath(const Disk *d, const char *path) {
    for (size_t low = 0, high = d->count; low < high;) {
        size_t middle = (low + high) / 2;
        int order = strcmp(path, d->all[middle].path);
        if (!order) return &d->all[middle];
        if (order < 0) high = middle;
        else low = middle + 1;
    }
    return NULL;
}

static int isFile(const Output *o) { return o && strcmp(o->state, "directory") && strcmp(o->state, "linked"); }

// Follows FIRST and then REST from there, one name at a time from the bundle's root, as a disk does. 0: it leaves Contents,
// or goes round in a circle.
static int follow(Disk *d, const char *first, const char *rest) {
    const char *left[MaxLinks + 2] = {rest, first};
    size_t depth = 2, links = 0;
    d->names = 0;
    while (depth) {
        const char *name = left[depth - 1];
        size_t n = strcspn(name, "/");
        if (!name[n]) depth--;
        else left[depth - 1] = name + n + 1;
        if (!n || (n == 1 && name[0] == '.')) continue;
        if (n == 2 && name[0] == '.' && name[1] == '.') {
            if (d->names < 2) return 0;
            d->names--;
        } else {
            size_t at = d->names ? d->ends[d->names - 1] : 0;
            if (at) d->units[at++] = '/';
            d->ends[d->names++] = at + EHNameFold(name, n, d->units + at);
        }
        const Output *o = withKey(d, d->units, d->ends[d->names - 1]);
        if (!o || strcmp(o->state, "linked")) continue;
        // platform: MAXSYMLINKS is 32 on 10.9 (sys/param.h)
        if (++links > MaxLinks) return 0;
        d->names--;
        left[depth++] = EHTextAt(o->output, F(link, "target"));
    }
    return d->names > 0;
}

// spec: receipt-schema.json, rule paths -- one directory has one name on a disk. Two outputs that are next to each other by
//       their folded paths
static int isOneSpelling(const Output *a, const Output *b) {
    size_t folded = 0, spelled = 0;
    for (size_t i = 0; i < a->length && i < b->length && a->key[i] == b->key[i]; i++) folded += a->key[i] == '/';
    for (size_t i = 0; a->path[i] && a->path[i] == b->path[i]; i++) spelled += a->path[i] == '/';
    return spelled >= folded;
}

// spec: receipt-schema.json, rule paths -- the same for names that are the same in NFC, which a disk may have as two. The names
//       of a path end in 0 here, which sorts before any other unit, so a file is next to what would be under it
static int isOneName(const Output *a, const Output *b) {
    size_t alike = 0, spelled = 0;
    for (size_t i = 0; i < a->nameLength && i < b->nameLength && a->name[i] == b->name[i]; i++) alike += !a->name[i];
    for (size_t i = 0;; i++) {
        int ends = !a->path[i] || a->path[i] == '/', other = !b->path[i] || b->path[i] == '/';
        if (ends != other || (!ends && a->path[i] != b->path[i])) break;
        spelled += (size_t)ends;
        if (!a->path[i] || !b->path[i]) break;
    }
    return spelled >= alike;
}

// Where each of the payload's roots leads to, and how the outputs spell that
static void findRoots(Disk *d) {
    for (int i = 0; i < 3; i++) {
        if (!follow(d, "Contents/Resources", Roots[i])) continue;
        size_t n = d->ends[d->names - 1];
        for (size_t o = 0; o < d->count && !d->roots[i].spelled; o++) {
            const Output *at = &d->all[o];
            if (at->length <= n || at->key[n] != '/' || memcmp(at->key, d->units, n * sizeof *d->units)) continue;
            const char *end = at->path;
            for (size_t names = d->names; names; names--) end = strchr(end, '/') + 1;
            d->roots[i].spelled = at->path;
            d->roots[i].length = (size_t)(end - at->path);
        }
    }
}

// spec: grammar.md "The recorded set", rule 6 -- whether the runtime would name the file that PRELOAD leads to as PRELOAD
static int isPreload(Disk *d, const char *preload) {
    if (strlen(preload) > MaxPath || !follow(d, "Contents/Resources", preload)) return 0;
    const Output *o = withKey(d, d->units, d->ends[d->names - 1]);
    if (!isFile(o)) return 0;
    for (int i = 0; i < 3; i++) {
        size_t n = strlen(Roots[i]), base = d->roots[i].length;
        if (base && !strncmp(o->path, d->roots[i].spelled, base))
            return !strncmp(preload, Roots[i], n) && preload[n] == '/' && !strcmp(preload + n + 1, o->path + base);
    }
    return 0;
}

static int need(const Disk *d, const char *path, const char *what, char *why, size_t size) {
    return isFile(atPath(d, path)) || EHRefused(why, size, "%s, %.200s, is no file of files.outputs", what, path);
}

static int pathsOn(const Reading *r, Disk *d, char *why, size_t size) {
    const EHJSON *entry = EHAt(r->root, F(receipt, "entry")), *addons = EHAt(EHAt(r->root, F(receipt, "requirements")), F(requirements, "node"));
    char path[2 * MaxPath + 64];
    snprintf(path, sizeof path, "Contents/MacOS/%s", EHTextAt(EHAt(EHAt(r->root, F(receipt, "input")), F(input, "bundle")), F(bundle, "executable")));
    if (!need(d, path, "the launcher", why, size)) return 0;
    snprintf(path, sizeof path, "Contents/Resources/%s/%s", EHTextAt(entry, F(entry, "payload")), EHTextAt(entry, F(entry, "main")));
    if (!need(d, path, "the main script", why, size)) return 0;
    EACH(a, addons) if (!need(d, EHTextAt(a, F(napi-addon, "path")), "an addon", why, size)) return 0;
    EACH(l, EHAt(EHAt(r->root, F(receipt, "files")), F(files, "load_before"))) {
        const char *addon = EHTextAt(l, F(load, "addon"));
        int known = 0;
        EACH(i, EHAt(l, F(load, "images"))) if (!need(d, EHJSONString(i), "an image to load", why, size)) return 0;
        EACH(a, addons) known |= is(EHTextAt(a, F(node-addon, "path")), addon);
        if (!known) return EHRefused(why, size, "%.200s is no addon of requirements.node", addon);
    }
    EACH(c, creations(r)) if (!need(d, EHTextAt(EHAt(c, F(page-creation, "source")), F(place, "path")), "a creation's source", why, size)) return 0;
    EACH(f, EHAt(r->root, F(receipt, "findings")))
        EACH(p, EHAt(f, F(id-finding, "places"))) if (!need(d, EHTextAt(p, F(place, "path")), "a finding's place", why, size)) return 0;
    EACH(a, EHAt(r->root, F(receipt, "adaptations"))) {
        const Output *o = atPath(d, EHTextAt(a, F(adaptation, "path")));
        if (!o || strcmp(o->state, "adapted")) return EHRefused(why, size, "an adaptation is of %.200s, which isn't adapted", EHTextAt(a, F(adaptation, "path")));
    }
    for (size_t i = 0; i < d->count; i++) {
        const Output *o = &d->all[i], *next = i + 1 < d->count ? d->byKey[i + 1] : NULL;
        if (is(EHTextAt(o->output, F(plain-file, "original")), o->path)) return EHRefused(why, size, "%.200s has an original that is its path", o->path);
        if (next && !keyOrder(d->byKey[i]->key, d->byKey[i]->length, next->key, next->length))
            return EHRefused(why, size, "%.200s and %.200s are one on a Mac's disk", d->byKey[i]->path, next->path);
        if (next && !isOneSpelling(d->byKey[i], next)) return EHRefused(why, size, "%.200s and %.200s spell a directory in two ways", d->byKey[i]->path, next->path);
        if (next && !isOneName(d->byName[i], d->byName[i + 1]))
            return EHRefused(why, size, "%.200s and %.200s have a name in two spellings", d->byName[i]->path, d->byName[i + 1]->path);
    }
    static const char *const own[] = {EHReceiptPath, EHReceiptPath ".sha256"};
    for (int i = 0; i < 2; i++)
        if (withKey(d, d->units, EHNameFold(own[i], strlen(own[i]), d->units))) return EHRefused(why, size, "it lists itself");
    for (size_t i = 0; i < d->count; i++)
        for (size_t n = 1; n < d->all[i].length; n++)
            if (d->all[i].key[n] == '/' && withKey(d, d->all[i].key, n)) return EHRefused(why, size, "%.200s is under another output", d->all[i].path);
    for (size_t i = 0; i < d->count; i++)
        if (!strcmp(d->all[i].state, "linked") && !follow(d, d->all[i].path, ""))
            return EHRefused(why, size, "the link %.200s leaves Contents, or goes round in a circle", d->all[i].path);
    findRoots(d);
    EACH(c, creations(r))
        for (const EHJSON *x = EHAt(EHAt(c, F(page-creation, "values")), "preload"), *v = NULL; x && (v = several(x, v));)
            if (!isNull(v) && !isPreload(d, EHJSONString(v)))
                return EHRefused(why, size, "the preload %.200s is no file of the payload, or not as the runtime names it", EHJSONString(v));
    return 1;
}

static int paths(const Reading *r, char *why, size_t size) {
    Disk d = {.count = 0};
    size_t count = EHJSONCount(outputs(r));
    uint16_t key[3 * MaxPath], name[3 * MaxPath];
    int ok = 1;
    d.all = calloc(count, sizeof *d.all);
    d.byKey = calloc(count, sizeof *d.byKey);
    d.byName = calloc(count, sizeof *d.byName);
    d.units = malloc(3 * MaxFollowed * sizeof *d.units);
    d.ends = malloc(MaxFollowed * sizeof *d.ends);
    if (!d.all || !d.byKey || !d.byName || !d.units || !d.ends) ok = EHRefused(why, size, "no memory");
    for (const EHJSON *f = EHJSONFirst(outputs(r)); ok && f; f = EHJSONNext(f)) {
        Output *o = &d.all[d.count];
        *o = (Output){.output = f, .path = EHTextAt(f, F(plain-file, "path")), .state = EHTextAt(f, F(output, "state"))};
        o->length = EHNameFold(o->path, strlen(o->path), key);
        o->nameLength = EHNameKey(o->path, strlen(o->path), name);
        o->key = malloc((o->length + o->nameLength + 1) * sizeof *key);
        if (!o->key) { ok = EHRefused(why, size, "no memory"); break; }
        memcpy(o->key, key, o->length * sizeof *key);
        o->name = o->key + o->length;
        for (size_t i = 0; i < o->nameLength; i++) o->name[i] = name[i] == '/' ? 0 : name[i];
        o->name[o->nameLength++] = 0;
        d.byName[d.count] = d.byKey[d.count] = o;
        d.count++;
    }
    if (ok) {
        qsort(d.byKey, d.count, sizeof *d.byKey, byKey);
        qsort(d.byName, d.count, sizeof *d.byName, byName);
        ok = pathsOn(r, &d, why, size);
    }
    for (size_t i = 0; i < d.count; i++) free(d.all[i].key);
    free(d.all);
    free(d.byKey);
    free(d.byName);
    free(d.units);
    free(d.ends);
    return ok;
}

// An adaptation, or a creation's source. BEFORE is the latest end of those of the same file up to this one.
typedef struct { const char *path; int64_t start, end, outStart, outEnd, before; } Span;

static int bySpan(const void *a, const void *b) {
    const Span *x = a, *y = b;
    int order = strcmp(x->path, y->path);
    if (order) return order;
    if (x->start != y->start) return x->start < y->start ? -1 : 1;
    if (x->end != y->end) return x->end < y->end ? -1 : 1;
    if (x->outStart != y->outStart) return x->outStart < y->outStart ? -1 : 1;
    return x->outEnd == y->outEnd ? 0 : x->outEnd < y->outEnd ? -1 : 1;
}

static Span span(const EHJSON *path, const EHJSON *range) {
    return (Span){.path = EHJSONString(path), .start = EHJSONInteger(EHAt(range, F(range, "start"))), .end = EHJSONInteger(EHAt(range, F(range, "end")))};
}

static int rangesOf(Span *sources, size_t sourceCount, Span *edits, size_t editCount, char *why, size_t size) {
    qsort(sources, sourceCount, sizeof *sources, bySpan);
    qsort(edits, editCount, sizeof *edits, bySpan);
    for (size_t i = 0; i < sourceCount; i++) {
        Span *s = &sources[i];
        s->before = i && !strcmp(s[-1].path, s->path) && s[-1].before > s->end ? s[-1].before : s->end;
    }
    size_t s = 0;
    for (size_t i = 0; i < editCount; i++) {
        const Span *a = &edits[i];
        if (i && !strcmp(a[-1].path, a->path) && (a[-1].end > a->start || a[-1].outEnd > a->outStart))
            return EHRefused(why, size, "two adaptations of %.200s overlap, or change places", a->path);
        // the last source that starts before the edit's end: the edits' ends are in order too, by what was just checked
        for (int order; s < sourceCount && ((order = strcmp(sources[s].path, a->path)) < 0 || (!order && sources[s].start < a->end));) s++;
        if (s && !strcmp(sources[s - 1].path, a->path) && sources[s - 1].before > a->start)
            return EHRefused(why, size, "an adaptation of %.200s is in a creation's source", a->path);
    }
    return 1;
}

static int ranges(const Reading *r, char *why, size_t size) {
    const EHJSON *adaptations = EHAt(r->root, F(receipt, "adaptations"));
    size_t sources = 0, edits = 0;
    EACH(c, creations(r)) {
        const EHJSON *p = EHAt(c, F(page-creation, "source"));
        Span s = span(EHAt(p, F(place, "path")), p);
        if (s.start >= s.end) return EHRefused(why, size, "a creation's source has %lld to %lld", (long long)s.start, (long long)s.end);
    }
    EACH(f, EHAt(r->root, F(receipt, "findings"))) EACH(p, EHAt(f, F(id-finding, "places"))) {
        Span s = span(EHAt(p, F(place, "path")), p);
        if (s.start >= s.end) return EHRefused(why, size, "a finding's place has %lld to %lld", (long long)s.start, (long long)s.end);
    }
    Span *all = calloc(EHJSONCount(creations(r)) + EHJSONCount(adaptations) + 1, sizeof *all);
    if (!all) return EHRefused(why, size, "no memory");
    EACH(c, creations(r)) {
        const EHJSON *p = EHAt(c, F(page-creation, "source"));
        all[sources++] = span(EHAt(p, F(place, "path")), p);
    }
    int ok = 1;
    EACH(a, adaptations) {
        Span e = span(EHAt(a, F(adaptation, "path")), EHAt(a, F(adaptation, "original"))), o = span(NULL, EHAt(a, F(adaptation, "output")));
        e.outStart = o.start;
        e.outEnd = o.end;
        if (ok && (e.start > e.end || o.start > o.end)) ok = EHRefused(why, size, "an adaptation of %.200s ends before it starts", e.path);
        all[sources + edits++] = e;
    }
    ok = ok && rangesOf(all, sources, all + sources, edits, why, size);
    free(all);
    return ok;
}

static int names(const Reading *r, char *why, size_t size) {
    EACH(f, EHAt(r->root, F(receipt, "findings"))) {
        int n = !!EHAt(f, F(id-finding, "event")) + !!EHAt(f, F(id-finding, "member"));
        if (n > 1) return EHRefused(why, size, "a finding has event and member");
        if (!n && EHAt(f, F(candidates-finding, "candidates"))) return EHRefused(why, size, "a finding with candidates has neither event nor member");
    }
    return 1;
}

static int support(const Reading *r, char *why, size_t size) {
    int strict = is(EHTextAt(r->root, F(receipt, "mode")), "strict");
    EACH(f, EHAt(r->root, F(receipt, "findings"))) {
        const char *outcome = EHTextAt(f, F(id-finding, "outcome")), *status = EHTextAt(f, F(id-finding, "status")), *id = EHTextAt(f, F(id-finding, "id"));
        if (is(outcome, "supported") && !is(status, "full") && !is(status, "partial"))
            return EHRefused(why, size, "%s is supported, and its status is %s", id, status);
        if (strict && (is(outcome, "unresolved") || is(outcome, "unsupported")) && isNull(EHAt(f, F(id-finding, "note"))))
            return EHRefused(why, size, "the finding of %s in a strict receipt is %s, and has no note of what may happen", id ? id : "several candidates", outcome);
    }
    return 1;
}

// One adaptation, and whether a finding names its use
typedef struct { const char *path; int64_t start, end; const EHJSON *entry; int used; } Edit;

static int byEdit(const void *a, const void *b) {
    const Edit *x = a, *y = b;
    int order = strcmp(x->path, y->path);
    return order ? order : x->start < y->start ? -1 : x->start > y->start;
}

// The first of the edits, which share no byte, that is of PATH and ends after START; or of a later path
static Edit *firstAfter(Edit *edits, size_t count, const char *path, int64_t start) {
    size_t low = 0, high = count;
    while (low < high) {
        size_t middle = (low + high) / 2;
        int order = strcmp(edits[middle].path, path);
        if (order < 0 || (!order && edits[middle].end <= start)) low = middle + 1;
        else high = middle;
    }
    return edits + low;
}

static int allFit(const Reading *r, const EHJSON *finding, const char *world) {
    const char *id = EHTextAt(finding, F(id-finding, "id"));
    if (id) {
        // spec: grammar.md "Findings", rule 2 -- a use whose owner its code doesn't have names that owner alone, in any world
        int alone = !strncmp(id, "api:", 4) && !strpbrk(id, ".#");
        return (alone && is(EHTextAt(finding, F(id-finding, "outcome")), "unresolved")) || EHContentFits(r->content, id, world);
    }
    EACH(i, EHAt(finding, F(candidates-finding, "candidates"))) if (!EHContentFits(r->content, EHJSONString(i), world)) return 0;
    return 1;
}

static int vocabularyOf(const Reading *r, Edit *edits, size_t count, char *why, size_t size) {
    EACH(f, EHAt(r->root, F(receipt, "findings"))) {
        const EHJSON *candidates = EHAt(f, F(candidates-finding, "candidates"));
        const char *id = candidates ? EHJSONString(EHJSONFirst(candidates)) : EHTextAt(f, F(id-finding, "id"));
        const char *outcome = EHTextAt(f, F(id-finding, "outcome"));
        int adapts = is(outcome, "will-adapt");
        EACH(p, EHAt(f, F(id-finding, "places"))) {
            Span s = span(EHAt(p, F(place, "path")), p);
            Edit *e = firstAfter(edits, count, s.path, s.start);
            int exact = e < edits + count && !strcmp(e->path, s.path) && e->start == s.start && e->end == s.end;
            if (adapts != exact)
                return EHRefused(why, size, "%s is %s at %lld in %.200s, and that use is %sedited", id, outcome, (long long)s.start, s.path, exact ? "" : "not ");
            if (exact) {
                if (!EHHas(EHAt(e->entry, F(entry, "implements")), id))
                    return EHRefused(why, size, "%s doesn't implement %s", EHTextAt(e->entry, F(entry, "name")), id);
                e->used = 1;
                continue;
            }
            for (; e < edits + count && !strcmp(e->path, s.path) && e->start < s.end; e++) {
                if (!(e->start <= s.start && s.end <= e->end) && !(s.start <= e->start && e->end <= s.end))
                    return EHRefused(why, size, "the use of %s at %lld in %.200s crosses an edge of an adaptation", id, (long long)s.start, s.path);
                if (!allFit(r, f, EHTextAt(e->entry, F(entry, "world"))))
                    return EHRefused(why, size, "%.200s is edited at %lld, in code that runs outside %s, as %s says", s.path, (long long)e->start,
                                     EHTextAt(e->entry, F(entry, "world")), id);
            }
        }
    }
    for (size_t i = 0; i < count; i++)
        if (!edits[i].used) return EHRefused(why, size, "the adaptation of %.200s at %lld is of no use that a finding names", edits[i].path, (long long)edits[i].start);
    return 1;
}

static int vocabulary(const Reading *r, char *why, size_t size) {
    const EHJSON *adaptations = EHAt(r->root, F(receipt, "adaptations"));
    size_t count = 0;
    Edit *edits = calloc(EHJSONCount(adaptations) + 1, sizeof *edits);
    if (!edits) return EHRefused(why, size, "no memory");
    int ok = 1;
    EACH(a, adaptations) {
        const char *name = EHTextAt(a, F(adaptation, "entry")), *world = EHTextAt(a, F(adaptation, "world"));
        const EHJSON *entry = EHContentAdaptation(r->content, name), *withdrawn = EHAt(entry, F(entry, "withdrawn"));
        Span s = span(EHAt(a, F(adaptation, "path")), EHAt(a, F(adaptation, "original"))), o = span(NULL, EHAt(a, F(adaptation, "output")));
        if (!is(world, EHTextAt(entry, F(entry, "world")))) ok = EHRefused(why, size, "%s is not defined in %s", name, world);
        else if (withdrawn && EHReceiptContent(r->receipt) >= EHJSONInteger(withdrawn)) ok = EHRefused(why, size, "%s was withdrawn before the app was converted", name);
        else if (o.start >= o.end) ok = EHRefused(why, size, "an adaptation of %.200s leaves nothing", s.path);
        else if (s.start >= s.end) ok = EHRefused(why, size, "an adaptation of %.200s replaces nothing, so it is of no use", s.path);
        if (!ok) break;
        edits[count++] = (Edit){.path = s.path, .start = s.start, .end = s.end, .entry = entry};
    }
    // the rule ranges was checked, so none of a file's edits overlap
    qsort(edits, count, sizeof *edits, byEdit);
    ok = ok && vocabularyOf(r, edits, count, why, size);
    free(edits);
    return ok;
}

int EHReceiptObeys(const EHReceipt *receipt, const EHContent *content, char *why, size_t size) {
    static const struct { const char *id; int (*obeys)(const Reading *, char *, size_t); } rules[] = {
        {"fuses", fuses}, {"environment", environment}, {"provenance", provenance}, {"records", records}, {"paths", paths},
        {"ranges", ranges}, {"names", names}, {"support", support}, {"vocabulary", vocabulary}};
    Reading r = {receipt, EHReceiptRoot(receipt), content, EHReceiptVersion(receipt)};
    char what[700];
    for (size_t i = 0; i < sizeof rules / sizeof *rules; i++)
        if (!rules[i].obeys(&r, what, sizeof what)) return EHRefused(why, size, "%s: %s", rules[i].id, what);
    return 1;
}
