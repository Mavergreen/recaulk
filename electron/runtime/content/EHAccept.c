#include "EHAccept.h"
#include "EHNames.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { No = 0, Yes = 1, Unsure = -1 };
#define UNREAD (&EHJSONUnread)

// A value for each preference of the row, in its order. NULL: not set.
typedef struct { const EHJSON *at[EHMaxPreferences]; } Values;
typedef struct { const char *at[320]; size_t count; } Names;

// What the app has done.
typedef struct {
    int sandboxed;
    char **switches;                // each "name=value"
    size_t count;
    unsigned char *classes;         // by the class's place: whether the app uses it
} Done;

struct EHAppState {
    const EHContent *content;
    const EHReceipt *receipt;
    const EHJSON *row, *classes;
    const EHJSON *preferences[EHMaxPreferences];    // the row's
    size_t count;
    size_t session, partition, preload;             // their places in it
    Done done;
    EHJSON *names;                  // EHAcceptNames's
};

// spec: receipt-schema.json, handler-records -- as constraints.json names them
enum { HandlerCount = 3 };
static const char *const HandlerNames[HandlerCount] = {"navigation", "permission", "window_open"};

typedef struct {
    const char *kind;
    const EHJSON *handlers[HandlerCount];
    Values given;                   // with each null as it came
    unsigned char decided[EHMaxPreferences];
    Names strange;                  // names that the version lacks
} Creation;

typedef struct {
    const char *outcome;
    Names names;
    const EHJSON *class;
    Values explicit, real;
} Verdict;

static const EHJSON *field(const EHJSON *object, const char *name) { return EHJSONMember(object, name); }
static const char *text(const EHJSON *object, const char *name) { return EHJSONString(EHJSONMember(object, name)); }
static int is(const char *a, const char *b) { return a && !strcmp(a, b); }

static void note(Names *names, const char *name) {
    for (size_t i = 0; i < names->count; i++) if (!strcmp(names->at[i], name)) return;
    if (names->count < sizeof names->at / sizeof *names->at) names->at[names->count++] = name;
}

static const char *nameAt(const EHAppState *app, size_t i) { return text(app->preferences[i], "name"); }

// The place of a name in the row, or the row's count.
static size_t place(const EHAppState *app, const char *name) {
    size_t i = 0;
    while (i < app->count && strcmp(nameAt(app, i), name)) i++;
    return i;
}

static int same(const EHJSON *a, const EHJSON *b) { return a == b || (a && b && a != UNREAD && b != UNREAD && EHJSONSame(a, b)); }
static int isNull(const EHJSON *v) { return !v || (v != UNREAD && EHJSONTypeOf(v) == EHJSONIsNull); }

static int has(const EHJSON *list, const EHJSON *value) {
    for (const EHJSON *i = EHJSONFirst(list); i; i = EHJSONNext(i)) if (same(i, value)) return 1;
    return 0;
}

// An app-wide boolean record, with what the app has done.
static const EHJSON *record(const EHAppState *app, const char *name) {
    if (is(name, "enable_sandbox") && app->done.sandboxed) return &EHJSONTrue;
    const EHJSON *v = EHReceiptApp(app->receipt, name).value;
    return v ? v : UNREAD;
}

static int typed(const EHJSON *value, const EHJSON *types) {
    static const char *const names[] = {[EHJSONIsNull] = "null", [EHJSONIsBoolean] = "boolean", [EHJSONIsInteger] = "number",
        [EHJSONIsNumber] = "number", [EHJSONIsString] = "string", [EHJSONIsArray] = "list", [EHJSONIsObject] = "object"};
    return EHHas(types, names[EHJSONTypeOf(value)]);
}

// spec: defaultslib._explicit -- without what has no effect, and unread where the type is wrong
static void normalize(const EHAppState *app, const Values *given, Values *out) {
    for (size_t i = 0; i < app->count; i++) {
        const EHJSON *v = given->at[i];
        const char *null = text(app->preferences[i], "null");
        if (v && isNull(v)) v = is(null, "unset") ? NULL : is(null, "false") ? &EHJSONFalse : UNREAD;
        // spec: electron web_contents_preferences.cc -- "preload script must have absolute path.", and it is not used
        if (v && i == app->preload && EHJSONString(v) && !*EHJSONString(v)) v = NULL;
        // `session` is its store's name here, and not the object of the table's type
        if (v && v != UNREAD && i != app->session && !typed(v, field(app->preferences[i], "types"))) v = UNREAD;
        out->at[i] = v;
    }
}

typedef struct {
    const EHAppState *app;
    const Values *explicit;
    Values *out;
    unsigned char busy[EHMaxPreferences];
} Work;

static const EHJSON *valueOf(Work *w, const char *name);

static int holds(Work *w, const EHJSON *conditions) {
    int unsure = 0;
    for (const EHJSON *k = EHJSONFirst(conditions); k; k = EHJSONNext(k)) {
        const EHJSON *v = valueOf(w, text(k, "name"));
        if (v == UNREAD) unsure = 1;
        else if (!has(field(k, "in"), v)) return No;
    }
    return unsure ? Unsure : Yes;
}

static const EHJSON *valueOf(Work *w, const char *name) {
    size_t i = place(w->app, name);
    if (i == w->app->count) return record(w->app, name);
    if (w->out->at[i]) return w->out->at[i];
    if (w->busy[i]) return UNREAD;      // it depends on itself, which the content's builder refuses
    w->busy[i] = 1;
    const EHJSON *p = w->app->preferences[i], *v = w->explicit->at[i];
    if (!v) {
        v = field(p, "default");
        for (const EHJSON *when = EHJSONFirst(field(p, "when")); when; when = EHJSONNext(when)) {
            int held = holds(w, field(when, "if"));
            if (held == No) continue;
            v = held == Yes ? field(when, "default") : UNREAD;
            break;
        }
    }
    return w->out->at[i] = v;
}

static void put(Work *w, int held, const EHJSON *set) {
    for (const EHJSON *m = EHJSONFirst(set); m && held != No; m = EHJSONNext(m)) {
        const EHJSON **to = &w->out->at[place(w->app, EHJSONKey(m))];
        if (held == Yes) *to = m;
        else if (!same(*to, m)) *to = UNREAD;
    }
}

// spec: defaults-table.md "Effective values" -- a value for every preference of the row
static void work(const EHAppState *app, const Values *explicit, Values *out) {
    Work w = {.app = app, .explicit = explicit, .out = out};
    memset(out, 0, sizeof *out);
    for (size_t i = 0; i < app->count; i++) valueOf(&w, nameAt(app, i));
    for (const EHJSON *s = EHJSONFirst(field(app->row, "after_defaults")); s; s = EHJSONNext(s)) put(&w, holds(&w, field(s, "if")), field(s, "set"));
    for (const EHJSON *s = EHJSONFirst(field(app->row, "app")); s; s = EHJSONNext(s)) {
        const EHJSON *called = record(app, text(s, "if"));
        put(&w, called == UNREAD ? Unsure : EHJSONIs(called, 1), field(s, "set"));
    }
}

// The store's name: "" for the default one, or NULL for one that is not known.
static const char *store(const EHAppState *app, const Values *real) {
    const EHJSON *v = real->at[app->session];
    if (isNull(v)) v = real->at[app->partition];
    return isNull(v) ? "" : EHJSONString(v);
}

static const char *partitionKind(const char *name) {
    return !name ? NULL : !*name ? "default" : !strncmp(name, "persist:", 8) ? "persist" : "memory";
}

static int meets(const EHJSON *k, const EHJSON *value) {
    const char *kind = text(k, "kind");
    if (is(kind, "any")) return Yes;
    if (value == UNREAD) return Unsure;
    if (is(kind, "none")) return isNull(value) || EHJSONIs(value, 0) || (EHJSONTypeOf(value) == EHJSONIsArray && !EHJSONCount(value));
    if (is(kind, "equals")) return same(value, field(k, "value"));
    return is(kind, "one-of") && has(field(k, "values"), value);
}

static int meetsPartition(const EHJSON *k, const char *kind) {
    if (is(text(k, "kind"), "any")) return Yes;
    if (!kind) return Unsure;
    return is(text(k, "kind"), "partition") && EHHas(field(k, "allowed"), kind);
}

// spec: grammar.md "Switches whose names cannot be read" -- VALUE is NULL for one that could not be read
static int listed(const EHJSON *values, const char *name, size_t length, const char *value) {
    static const char first[] = "abcdefghijklmnopqrstuvwxyz0123456789", rest[] = "abcdefghijklmnopqrstuvwxyz0123456789-_";
    if (!length || !strchr(first, name[0]) || strspn(name, rest) < length) return 0;
    for (const EHJSON *i = EHJSONFirst(values); i; i = EHJSONNext(i)) {
        const char *v = EHJSONString(i);
        if (strncmp(v, name, length)) continue;
        if (!v[length] || (v[length] == '=' && (!value || !strcmp(v + length + 1, value)))) return 1;
    }
    return 0;
}

static int itemListed(const EHJSON *values, const char *item) {
    size_t n = strcspn(item, "=");
    return listed(values, item, n, item[n] ? item + n + 1 : NULL);
}

// An app-wide record against a class's constraint.
static int meetsRecord(const EHAppState *app, const char *name, const EHJSON *k) {
    EHRecorded r = EHReceiptApp(app->receipt, name);
    if (EHJSONTypeOf(r.value) != EHJSONIsArray) return meets(k, record(app, name));
    int switches = is(name, "switches"), more = r.from != EHExplicit || (switches && app->done.count);
    const char *kind = text(k, "kind");
    if (is(kind, "any")) return Yes;
    if (is(kind, "none")) return !EHJSONCount(r.value) && !more;
    if (!is(kind, "subset")) return No;
    const EHJSON *values = field(k, "values");
    for (const EHJSON *i = EHJSONFirst(r.value); i; i = EHJSONNext(i))
        if (switches ? !itemListed(values, EHJSONString(i)) : !EHHas(values, EHJSONString(i))) return No;
    for (size_t i = 0; switches && i < app->done.count; i++) if (!itemListed(values, app->done.switches[i])) return No;
    return r.from == EHUnresolved ? Unsure : Yes;
}

static int isIsolation(const EHAppState *app, size_t i) { return is(EHContentPreferenceClass(app->content, nameAt(app, i)), "isolation"); }

typedef struct { Names no, unsure; } Against;

static void weigh(Against *a, const char *name, int verdict) {
    if (verdict == No) note(&a->no, name);
    else if (verdict == Unsure) note(&a->unsure, name);
}

// Whether there is a preload for its pages: the creation's own, or a session's.
static int hasPreload(const EHAppState *app, const EHJSON *own) {
    const EHJSON *sessions = record(app, "session_preloads");
    if (EHJSONIs(sessions, 1) || (own != UNREAD && !isNull(own))) return Yes;
    return own == UNREAD || sessions == UNREAD ? Unsure : No;
}

// Which of a class's constraints are not looked at, by the preference's place.
typedef struct { unsigned char at[EHMaxPreferences]; } Skipped;

// spec: defaultslib._against -- SKIPPED may be NULL
static void against(const EHAppState *app, const EHJSON *class, const Creation *c, const Values *real, const Values *plain, const Skipped *skipped, Against *out) {
    memset(out, 0, sizeof *out);
    weigh(out, "kind", EHHas(field(class, "creations"), c->kind));
    for (const EHJSON *k = EHJSONFirst(field(class, "preferences")); k; k = EHJSONNext(k)) {
        size_t i = place(app, EHJSONKey(k));
        if (i < app->count && !(skipped && skipped->at[i])) weigh(out, EHJSONKey(k), meets(k, real->at[i]));
    }
    for (const EHJSON *k = EHJSONFirst(field(class, "app")); k; k = EHJSONNext(k)) weigh(out, EHJSONKey(k), meetsRecord(app, EHJSONKey(k), k));
    for (int i = 0; i < HandlerCount; i++) weigh(out, HandlerNames[i], meets(field(field(class, "handlers"), HandlerNames[i]), c->handlers[i]));
    weigh(out, "partition", meetsPartition(field(class, "partition"), partitionKind(store(app, real))));
    // spec: grammar.md "`remote`" -- every class refuses it
    size_t remote = place(app, "enableRemoteModule");
    if (remote < app->count && !(skipped && skipped->at[remote])) weigh(out, "remote", real->at[remote] == UNREAD ? Unsure : EHJSONIs(real->at[remote], 0));
    int preload = hasPreload(app, real->at[app->preload]);
    weigh(out, "preload", preload == Unsure ? Unsure : preload == !isNull(field(class, "preload")));
    for (size_t i = 0; i < app->count; i++)
        if (isIsolation(app, i))
            weigh(out, nameAt(app, i), real->at[i] == UNREAD || plain->at[i] == UNREAD ? Unsure : same(real->at[i], plain->at[i]));
    if (EHHas(field(class, "creations"), c->kind) && !EHEnforces(class, c->kind)) note(&out->no, "fixtures");
}

// spec: defaultslib.classify, of one creation as it really is. ONLY is the one class to look at, or NULL for all
static void judge(const EHAppState *app, const Creation *c, const EHJSON *only, const Skipped *skipped, Verdict *v) {
    memset(v, 0, sizeof *v);
    normalize(app, &c->given, &v->explicit);
    work(app, &v->explicit, &v->real);
    if (EHHas(field(EHContentFile(app->content, "classes.json"), "always_refused"), c->kind)) {
        v->outcome = "refused";
        note(&v->names, c->kind);
        return;
    }
    Values bare = v->explicit, plain;
    for (size_t i = 0; i < app->count; i++) if (isIsolation(app, i)) bare.at[i] = NULL;
    work(app, &bare, &plain);
    Names least = {.count = 0}, unsure = c->strange;
    int left = 0, sure = 0, first = 1;
    for (const EHJSON *class = EHJSONFirst(app->classes); class; class = EHJSONNext(class)) {
        Against a;
        if (only && class != only) continue;
        against(app, class, c, &v->real, &plain, skipped, &a);
        if (a.no.count) {
            if (first || a.no.count < least.count) least = a.no;
            first = 0;
            continue;
        }
        left++;
        sure += !a.unsure.count;
        for (size_t i = 0; i < a.unsure.count; i++) note(&unsure, a.unsure.at[i]);
        v->class = class;
    }
    // two classes at once is what the content's check of its classes rules out, and it refuses here too
    v->outcome = !left ? "unsupported" : left == 1 && sure && !unsure.count ? "supported" : "unresolved";
    v->names = !left ? least : unsure;
    if (strcmp(v->outcome, "supported")) v->class = NULL;
}

// spec: grammar.md "The recorded set", rule 6
static int isPayloadPath(const char *path) {
    static const char *const roots[] = {"app/", "app.asar/", "app.asar.unpacked/"};
    size_t root = 0;
    for (int i = 0; i < 3; i++) if (!strncmp(path, roots[i], strlen(roots[i]))) root = strlen(roots[i]);
    if (!root) return 0;
    for (const char *at = path + root;;) {
        size_t n = strcspn(at, "/");
        if (!n || (n == 1 && at[0] == '.') || (n == 2 && at[0] == '.' && at[1] == '.')) return 0;
        if (!at[n]) return 1;
        at += n + 1;
    }
}

// What an app gives at a creation or in a hook. HOLDER has `explicit`, `store` and `preload`.
static int given(const EHAppState *app, const EHJSON *holder, Values *out, Names *strange, char *why, size_t size) {
    const EHJSON *explicit = field(holder, "explicit"), *session = field(holder, "store"), *preload = field(holder, "preload");
    memset(out, 0, sizeof *out);
    if (EHJSONTypeOf(explicit) != EHJSONIsObject) return EHRefused(why, size, "a creation's explicit is not an object");
    for (const EHJSON *m = EHJSONFirst(explicit); m; m = EHJSONNext(m)) {
        const char *name = EHJSONKey(m);
        if (!strcmp(name, "session") || !strcmp(name, "preload")) return EHRefused(why, size, "a creation's %s is in explicit", name);
        size_t i = place(app, name);
        if (i < app->count) out->at[i] = m;
        else if (!EHNamed(field(app->row, "ignored"), name)) note(strange, name);
    }
    if (!isNull(session)) {
        if (!EHJSONString(session) && !EHJSONIs(session, 0)) return EHRefused(why, size, "a creation's store is not a name, null or false");
        out->at[app->session] = EHJSONString(session) ? session : UNREAD;
    }
    if (!isNull(preload)) {
        const char *path = EHJSONString(preload);
        if (!path && !EHJSONIs(preload, 0)) return EHRefused(why, size, "a creation's preload is not a path, null or false");
        if (path && *path && !isPayloadPath(path)) return EHRefused(why, size, "the preload %.200s is not a path in the app's payload", path);
        out->at[app->preload] = path ? preload : UNREAD;
    }
    return 1;
}

// spec: defaultslib.child -- the preferences of a window that a page of OPENER opened
static int child(const EHAppState *app, const Creation *opener, const EHJSON *how, Creation *out, char *why, size_t size) {
    const EHJSON *features = field(how, "features"), *hooks = field(how, "hooks"), *link = field(how, "link");
    if (EHJSONTypeOf(features) != EHJSONIsObject || EHJSONTypeOf(hooks) != EHJSONIsObject || EHJSONTypeOf(link) != EHJSONIsBoolean)
        return EHRefused(why, size, "a creation's opener has no features, hooks or link that it can read");
    if (opener->strange.count) return EHRefused(why, size, "the opener has a preference that is not known, %.64s", opener->strange.at[0]);
    const EHJSON *w = field(app->row, EHJSONIs(link, 1) ? "link_open" : "window_open"), *handlers = field(w, "handlers");
    Values own, parent, *to = &out->given;
    unsigned char ours[EHMaxPreferences] = {0};
    normalize(app, &opener->given, &own);
    work(app, &own, &parent);
    memset(to, 0, sizeof *to);
    if (is(text(w, "base"), "opener")) *to = is(opener->kind, "browser-window") || is(opener->kind, "window-open") ? own : parent;
    for (size_t i = 0; i < app->count; i++) ours[i] = to->at[i] && !own.at[i] && !field(features, nameAt(app, i));
    for (const EHJSON *f = EHJSONFirst(field(w, "features")); f; f = EHJSONNext(f)) {
        const EHJSON *v = field(features, EHJSONString(f));
        if (v) to->at[place(app, EHJSONString(f))] = v;
    }
    for (const EHJSON *h = EHJSONFirst(field(w, "inherit")); h; h = EHJSONNext(h)) {
        size_t i = place(app, text(h, "name"));
        const EHJSON *value = field(h, "value");
        if (parent.at[i] == UNREAD) { if (!same(to->at[i], value)) to->at[i] = UNREAD; }
        else if (same(parent.at[i], value)) { to->at[i] = value; ours[i] = 1; }
    }
    if (is(text(w, "session"), "own") && !isNull(to->at[app->session])) to->at[app->session] = UNREAD;
    for (const EHJSON *m = EHJSONFirst(hooks); m; m = EHJSONNext(m))
        if (!EHNamed(handlers, EHJSONKey(m))) return EHRefused(why, size, "Electron %s has no hook %.64s here", EHReceiptVersion(app->receipt), EHJSONKey(m));
    for (const EHJSON *h = EHJSONFirst(handlers); h; h = EHJSONNext(h)) {
        const EHJSON *hook = field(hooks, text(h, "name"));
        Names strange = {.count = 0};
        Values set;
        if (!hook) continue;
        if (!EHKeys(hook, "explicit preload store")) return EHRefused(why, size, "a hook has other fields than explicit, preload and store");
        if (!given(app, hook, &set, &strange, why, size)) return 0;
        if (!EHJSONIs(field(h, "preferences"), 1)) continue;
        for (size_t i = 0; i < app->count; i++) if (set.at[i]) { to->at[i] = set.at[i]; ours[i] = 0; }
        for (size_t i = 0; i < strange.count; i++) note(&out->strange, strange.at[i]);
    }
    if (is(text(w, "session"), "opener")) {
        to->at[app->partition] = own.at[app->partition];
        to->at[app->session] = own.at[app->session];
    }
    for (size_t i = 0; i < app->count; i++)
        out->decided[i] = ours[i] && to->at[i] && i != app->partition && i != app->preload && i != app->session;
    return 1;
}

static int readCreation(const EHAppState *app, const EHJSON *json, Creation *out, char *why, size_t size) {
    const EHJSON *opener = field(json, "opener"), *decided = field(json, "decided");
    memset(out, 0, sizeof *out);
    if (!EHKeys(json, "decided explicit handlers kind opener preload store"))
        return EHRefused(why, size, "a creation has other fields than decided, explicit, handlers, kind, opener, preload and store");
    out->kind = text(json, "kind");
    if (!out->kind || !EHHas(field(EHContentFile(app->content, "constraints.json"), "creations"), out->kind))
        return EHRefused(why, size, "%.64s is not a kind of creation", out->kind ? out->kind : "something");
    const EHJSON *handlers = field(json, "handlers");
    if (!EHKeys(handlers, "navigation permission window_open")) return EHRefused(why, size, "a creation's handlers are not the three of the app");
    for (int i = 0; i < HandlerCount; i++) out->handlers[i] = field(handlers, HandlerNames[i]);
    for (const EHJSON *h = EHJSONFirst(handlers); h; h = EHJSONNext(h))
        if (EHJSONTypeOf(h) != EHJSONIsBoolean) return EHRefused(why, size, "the handler record %s is not a boolean", EHJSONKey(h));
    if (!EHIsSet(decided)) return EHRefused(why, size, "a creation's decided is not a sorted set of names");
    Names strange = {.count = 0};
    if (!given(app, json, &out->given, &strange, why, size)) return 0;
    for (size_t i = 0; i < strange.count; i++)
        // spec: electron guest-view-manager makeWebPreferences -- Electron itself sets it, from allowpopups
        if (strcmp(out->kind, "webview") || strcmp(strange.at[i], "disablePopups")) note(&out->strange, strange.at[i]);
    for (const EHJSON *d = EHJSONFirst(decided); d; d = EHJSONNext(d)) {
        size_t i = place(app, EHJSONString(d));
        if (i < app->count) out->decided[i] = 1;
    }
    if (EHJSONTypeOf(opener) == EHJSONIsNull) return 1;
    if (strcmp(out->kind, "window-open") || !EHKeys(opener, "creation features hooks link"))
        return EHRefused(why, size, "only a window-open has an opener, of creation, features, hooks and link");
    if (EHJSONCount(field(json, "explicit")) || EHJSONCount(decided) || !isNull(field(json, "store")) || !isNull(field(json, "preload")))
        return EHRefused(why, size, "a window-open with an opener has preferences of its own");
    Creation parent;
    return readCreation(app, field(opener, "creation"), &parent, why, size) && child(app, &parent, opener, out, why, size);
}

static EHJSON *effectiveOf(const EHAppState *app, const Values *real, char *why, size_t size) {
    EHText t = {0};
    const char *name = store(app, real);
    EHTextAdd(&t, "{\"partition\":");
    if (name) EHTextString(&t, name);
    else EHTextAdd(&t, "null");
    for (size_t i = 0; i < app->count; i++) {
        if (i == app->session || i == app->partition || real->at[i] == UNREAD) continue;
        EHTextAdd(&t, ",");
        EHTextString(&t, nameAt(app, i));
        EHTextAdd(&t, ":");
        EHTextValue(&t, real->at[i]);
    }
    EHTextAdd(&t, "}");
    EHJSON *out = NULL;
    if (t.failed) EHRefused(why, size, "no memory");
    else out = EHJSONParse(t.text, t.length, 0, why, size);
    free(t.text);
    return out;
}

// spec: defaultslib._takes_unread
static int takesUnread(const EHAppState *app, const EHJSON *class, const char *name) {
    if (!strcmp(name, "preload")) return !isNull(field(class, "preload")) && EHJSONIs(record(app, "session_preloads"), 1);
    const EHJSON *k = !strcmp(name, "partition") ? field(class, "partition") : field(field(class, "preferences"), name);
    return k && is(text(k, "kind"), "any");
}

// Each value that a recorded one may have
#define EACH(one, value) \
    for (const EHJSON *one = EHJSONTypeOf(value) == EHJSONIsArray ? EHJSONFirst(value) : value; one; \
         one = EHJSONTypeOf(value) == EHJSONIsArray ? EHJSONNext(one) : NULL)

static int isAnyOf(const EHJSON *recorded, const EHJSON *value) {
    return EHJSONTypeOf(recorded) == EHJSONIsArray ? has(recorded, value) : same(recorded, value);
}

// spec: defaultslib.check_recorded's fits
static int fits(const EHAppState *app, const EHJSON *recorded, const Creation *c, const Verdict *v) {
    const char *name = EHJSONKey(recorded);
    size_t i = place(app, name);
    if (is(EHContentPreferenceClass(app->content, name), "inert") || i == app->count) return 1;
    EHRecorded r = EHRecordedValue(recorded);
    if (r.value == UNREAD) return takesUnread(app, v->class, name);
    if (i == app->partition) {
        const char *real = store(app, &v->real);
        EACH(one, r.value) if (is(EHJSONString(one), real)) return 1;
        return 0;
    }
    if (i == app->preload && v->real.at[i] != UNREAD && EHJSONString(v->real.at[i])) {
        // the real one is as the disk has it, and the receipt's is composed
        EACH(one, r.value) if (EHNameSame(EHJSONString(one), EHJSONString(v->real.at[i]))) return 1;
        return 0;
    }
    if (isAnyOf(r.value, v->real.at[i])) return 1;
    int tables = !v->explicit.at[i] || c->decided[i] || !same(v->real.at[i], v->explicit.at[i]);
    return r.from == EHDefault && tables && i != app->preload;
}

static void list(EHText *t, const char *key, const Names *names) {
    EHTextAdd(t, key);
    for (size_t i = 0; i < names->count; i++) {
        if (i) EHTextAdd(t, ",");
        EHTextString(t, names->at[i]);
    }
    EHTextAdd(t, "]");
}

const EHJSON *EHAcceptNames(const EHAppState *app) { return app ? app->names : NULL; }

// 0: no memory, and there are none.
static int keepNames(EHAppState *app, const Names *names) {
    EHText t = {0};
    EHJSONFree(app->names);
    list(&t, "[", names);
    app->names = t.failed ? NULL : EHJSONParse(t.text, t.length, 0, NULL, 0);
    free(t.text);
    return app->names != NULL;
}

int EHAcceptCreation(EHAppState *app, const EHJSON *creation, char classId[64], EHJSON **effective, char *why, size_t size) {
    Creation c;
    Verdict v;
    classId[0] = 0;
    *effective = NULL;
    if (why && size) why[0] = 0;
    if (!app) return EHRefused(why, size, "there is no receipt to compare with");
    Names missing = {.count = 0};
    if (!keepNames(app, &missing)) return EHRefused(why, size, "no memory");
    if (!readCreation(app, creation, &c, why, size)) return 0;
    judge(app, &c, NULL, NULL, &v);
    if (!v.class) {
        keepNames(app, &v.names);
        EHText t = {0};
        for (size_t i = 0; i < v.names.count; i++) {
            if (i) EHTextAdd(&t, ", ");
            EHTextAdd(&t, v.names.at[i]);
        }
        EHRefused(why, size, "this %s is %s: %s", c.kind, v.outcome, t.text && !t.failed ? t.text : "");
        free(t.text);
        return 0;
    }
    if (!store(app, &v.real)) return EHRefused(why, size, "this %s's session is from neither fromPartition nor the default one", c.kind);
    if (v.real.at[app->preload] == UNREAD) return EHRefused(why, size, "this %s's preload is not in the app's payload", c.kind);
    int found = 0;
    for (const EHJSON *r = EHJSONFirst(EHReceiptCreations(app->receipt)); r; r = EHJSONNext(r)) {
        const EHJSON *values = EHCreationValues(r), *m = EHJSONFirst(values);
        if (strcmp(EHCreationKind(r), c.kind)) continue;
        while (m && fits(app, m, &c, &v)) m = EHJSONNext(m);
        if (m) continue;
        found = 1;
        for (size_t i = 0; i < app->count; i++)
            if (i != app->session && !is(EHContentPreferenceClass(app->content, nameAt(app, i)), "inert") && !field(values, nameAt(app, i)))
                note(&missing, nameAt(app, i));
    }
    if (!found) return EHRefused(why, size, "this %s is not in the receipt's recorded set", c.kind);
    EHJSON *out = effectiveOf(app, &v.real, why, size);
    if (!out) return 0;
    if (!keepNames(app, &missing)) { EHJSONFree(out); return EHRefused(why, size, "no memory"); }
    size_t at = 0;
    for (const EHJSON *class = EHJSONFirst(app->classes); class != v.class; class = EHJSONNext(class)) at++;
    app->done.classes[at] = 1;
    snprintf(classId, 64, "%s", text(v.class, "id"));
    *effective = out;
    EHText t = {0};
    for (size_t i = 0; i < missing.count; i++) {
        EHTextAdd(&t, i ? ", " : "the receipt does not record ");
        EHTextAdd(&t, missing.at[i]);
    }
    if (missing.count && t.text) EHRefused(why, size, "%s", t.text);
    free(t.text);
    return 1;
}

int EHSchemePrivilegesMatchWK(const char *item) {
    // Measured on 10.9.5 (tests/electron/stage2.md, AWK-19 and AWK-20): serviceWorker.register() rejects eapp://
    // with TypeError, while corsEnabled, secure, standard, and supportFetchAPI all work without opt-in.
    static const char *const kWKDefaultPrivileges = "corsEnabled+secure+standard+supportFetchAPI";
    return item && EHIsPrivileges(item) && is(item, kWKDefaultPrivileges);
}

int EHAcceptAppUse(EHAppState *app, const char *name, const EHJSON *item, char *why, size_t size) {
    if (why && size) why[0] = 0;
    if (!app) return EHRefused(why, size, "there is no receipt to compare with");
    if (is(name, "enable_sandbox")) return app->done.sandboxed = 1;
    if (is(name, "scheme_privileges")) {
        const char *list = EHJSONString(item);
        if (!list || !EHIsPrivileges(list)) return EHRefused(why, size, "%.64s is not a scheme's privileges", list ? list : "something");
        return EHHas(EHReceiptApp(app->receipt, name).value, list) || EHRefused(why, size, "the receipt does not record scheme_privileges %.200s", list);
    }
    if (!is(name, "remote_package") && !is(name, "session_preloads")) return EHRefused(why, size, "%.64s is not a use that it checks", name ? name : "something");
    const EHJSON *recorded = record(app, name);
    int sessions = is(name, "session_preloads");
    if (sessions && !isNull(item) && !is(EHJSONString(item), "frame"))
        return EHRefused(why, size, "session_preloads: a session preload of type %.64s is not available", EHJSONString(item) ? EHJSONString(item) : "that is not text");
    // a class with a preload of its own takes an unresolved session preload, so a receipt may hold one
    return EHJSONIs(recorded, 1) || (sessions && recorded == UNREAD) || EHRefused(why, size, "the receipt does not record %s", name);
}

int EHAllowsPersistentPartition(const EHAppState *app, const char *classId) {
    size_t at = 0;
    for (const EHJSON *class = EHJSONFirst(app->classes); class; class = EHJSONNext(class), at++) {
        if (!app->done.classes[at] || (classId && !is(text(class, "id"), classId))) continue;
        const EHJSON *constraint = field(class, "partition");
        if (is(text(constraint, "kind"), "partition") && EHHas(field(constraint, "allowed"), "persist")) return 1;
    }
    return 0;
}

static int allows(EHAppState *app, const char *name, size_t length, const char *value, char *why, size_t size) {
    int used = 0;
    size_t at = 0;
    for (const EHJSON *class = EHJSONFirst(app->classes); class; class = EHJSONNext(class)) {
        if (!app->done.classes[at++]) continue;
        used = 1;
        if (listed(field(field(field(class, "app"), "switches"), "values"), name, length, value)) continue;
        return EHRefused(why, size, "the switch %.*s with the value \"%.64s\" is not in the list of %s", length < 64 ? (int)length : 64, name, value,
                         text(class, "id"));
    }
    if (!used) return EHRefused(why, size, "the switch %.*s: no enforced class takes what the receipt records", length < 64 ? (int)length : 64, name);
    size_t room = length + strlen(value) + 2;
    char *item = malloc(room);
    char **switches = realloc(app->done.switches, (app->done.count + 1) * sizeof *switches);
    if (switches) app->done.switches = switches;
    if (!item || !switches) { free(item); return EHRefused(why, size, "no memory"); }
    snprintf(item, room, "%.*s=%s", (int)length, name, value);
    for (size_t i = 0; i < app->done.count; i++) if (!strcmp(switches[i], item)) { free(item); return 1; }
    switches[app->done.count++] = item;
    return 1;
}

int EHAcceptSwitch(EHAppState *app, const char *name, const char *value, char *why, size_t size) {
    if (why && size) why[0] = 0;
    if (!app || !name) return EHRefused(why, size, app ? "a switch without a name" : "there is no receipt to compare with");
    return allows(app, name, strlen(name), value ? value : "", why, size);
}

int EHAcceptArgument(EHAppState *app, const char *argument, char *why, size_t size) {
    if (why && size) why[0] = 0;
    if (!app || !argument) return EHRefused(why, size, app ? "an argument that is not text" : "there is no receipt to compare with");
    if (argument[0] != '-') return 1;
    const char *name = argument + (argument[1] == '-' ? 2 : 1);
    size_t n = strcspn(name, "=");
    return allows(app, name, n, name[n] ? name + n + 1 : "", why, size);
}

// Whether a creation that this record is of could meet the constraint. A default may have been corrected since, so the
// table's own values count too.
static int couldMeet(const EHAppState *app, const EHJSON *k, const EHJSON *recorded) {
    EHRecorded r = EHRecordedValue(recorded);
    if (r.value == UNREAD) return meets(k, UNREAD) == Yes;
    if (EHJSONTypeOf(r.value) == EHJSONIsArray) {
        for (const EHJSON *i = EHJSONFirst(r.value); i; i = EHJSONNext(i)) if (meets(k, i) == Yes) return 1;
        return 0;
    }
    if (meets(k, r.value) == Yes) return 1;
    size_t i = place(app, EHJSONKey(recorded));
    if (r.from != EHDefault || i == app->count) return 0;
    if (meets(k, field(app->preferences[i], "default")) == Yes) return 1;
    for (const EHJSON *w = EHJSONFirst(field(app->preferences[i], "when")); w; w = EHJSONNext(w)) if (meets(k, field(w, "default")) == Yes) return 1;
    return 0;
}

static int couldBePartition(const EHJSON *k, const EHJSON *recorded) {
    const EHJSON *v = EHRecordedValue(recorded).value;
    if (v == UNREAD) return meetsPartition(k, NULL) == Yes;
    if (EHJSONTypeOf(v) != EHJSONIsArray) return meetsPartition(k, partitionKind(EHJSONString(v))) == Yes;
    for (const EHJSON *i = EHJSONFirst(v); i; i = EHJSONNext(i)) if (meetsPartition(k, partitionKind(EHJSONString(i))) == Yes) return 1;
    return 0;
}

static int couldHavePreload(const EHAppState *app, int wanted, const EHJSON *recorded) {
    const EHJSON *v = EHRecordedValue(recorded).value;
    int several = v != UNREAD && EHJSONTypeOf(v) == EHJSONIsArray;
    for (const EHJSON *i = several ? EHJSONFirst(v) : v; i; i = several ? EHJSONNext(i) : NULL) {
        int has = hasPreload(app, i);
        if (has == Unsure || has == wanted) return 1;
    }
    return 0;
}

// Whether something that this record is of could fall in the class. Handlers and switches are not looked at.
static int couldFallIn(const EHAppState *app, const EHJSON *class, const EHJSON *creation) {
    if (!EHEnforces(class, EHCreationKind(creation))) return 0;
    for (const EHJSON *k = EHJSONFirst(field(class, "app")); k; k = EHJSONNext(k))
        if (strcmp(EHJSONKey(k), "switches") && meetsRecord(app, EHJSONKey(k), k) == No) return 0;
    const EHJSON *values = EHCreationValues(creation);
    for (const EHJSON *k = EHJSONFirst(field(class, "preferences")); k; k = EHJSONNext(k)) {
        const EHJSON *r = field(values, EHJSONKey(k));
        if (r && !couldMeet(app, k, r)) return 0;
    }
    return couldBePartition(field(class, "partition"), field(values, "partition")) &&
           couldHavePreload(app, !isNull(field(class, "preload")), field(values, "preload"));
}

EHAppState *EHAppStateMake(const EHContent *content, const EHReceipt *receipt) {
    EHAppState *app = content && receipt ? calloc(1, sizeof *app) : NULL;
    if (!app) return NULL;
    app->content = content;
    app->receipt = receipt;
    app->row = EHContentRow(content, EHReceiptVersion(receipt));
    app->classes = field(EHContentFile(content, "classes.json"), "classes");
    for (const EHJSON *p = EHJSONFirst(field(app->row, "preferences")); p; p = EHJSONNext(p)) app->preferences[app->count++] = p;
    app->session = place(app, "session");
    app->partition = place(app, "partition");
    app->preload = place(app, "preload");
    app->done.classes = calloc(EHJSONCount(app->classes) + 1, 1);
    if (!app->row || !app->done.classes) { EHAppStateFree(app); return NULL; }
    // the classes that the receipt's sites use. One that a creation turns out to fall in joins them then
    size_t at = 0;
    for (const EHJSON *class = EHJSONFirst(app->classes); class; class = EHJSONNext(class), at++)
        for (const EHJSON *r = EHJSONFirst(EHReceiptCreations(receipt)); r; r = EHJSONNext(r))
            if (couldFallIn(app, class, r)) app->done.classes[at] = 1;
    return app;
}

const EHReceipt *EHAppStateReceipt(const EHAppState *app) { return app->receipt; }

void EHAppStateFree(EHAppState *app) {
    if (!app) return;
    for (size_t i = 0; i < app->done.count; i++) free(app->done.switches[i]);
    free(app->done.switches);
    free(app->done.classes);
    EHJSONFree(app->names);
    free(app);
}

// spec: receiptlib.py, check_configurations -- which of a record's values are looked at. The table's are those that it
// says are default(VERSION), but never partition and preload: grammar.md "The recorded set", rule 4, excuses neither
typedef enum { NotTheTables, All, NotTheTablesIsolation } Which;
// Each value that may be one of several, whose it is, and where the one goes that is tried.
typedef struct { struct { const char *name; const EHJSON *list; const EHJSON **to; int noneIsUnset; } at[EHMaxPreferences + HandlerCount]; size_t count; } Choices;

static const EHJSON *once(const EHJSON *value, int noneIsUnset) { return noneIsUnset && isNull(value) ? NULL : value; }

static void choose(Choices *all, const char *name, const EHJSON *value, const EHJSON **to, int noneIsUnset) {
    if (EHJSONTypeOf(value) != EHJSONIsArray) { *to = once(value, noneIsUnset); return; }
    all->at[all->count].name = name;
    all->at[all->count].list = value;
    all->at[all->count].to = to;
    all->at[all->count++].noneIsUnset = noneIsUnset;
}

static int isTheTables(const EHAppState *app, size_t i, EHRecorded r) { return r.from == EHDefault && i != app->partition && i != app->preload; }

static void take(const EHAppState *app, const EHJSON *record, Which which, Creation *c, Choices *all) {
    memset(c, 0, sizeof *c);
    all->count = 0;
    c->kind = EHCreationKind(record);
    for (int i = 0; i < HandlerCount; i++)
        choose(all, HandlerNames[i], EHRecordedValue(field(EHCreationHandlers(record), HandlerNames[i])).value, &c->handlers[i], 0);
    for (const EHJSON *m = EHJSONFirst(EHCreationValues(record)); m; m = EHJSONNext(m)) {
        size_t i = place(app, EHJSONKey(m));
        EHRecorded r = EHRecordedValue(m);
        if (i == app->count) continue;
        int tables = isTheTables(app, i, r);
        if (tables && (which == NotTheTables || (which == NotTheTablesIsolation && isIsolation(app, i)))) continue;
        // a recorded null is no preload; and one that the table gives is a preference that nobody set
        choose(all, nameAt(app, i), r.value, &c->given.at[i], tables || i == app->preload);
    }
}

static void noteAll(Names *names, const Names *more) { for (size_t i = 0; i < more->count; i++) note(names, more->at[i]); }

// Whether every combination of the values falls in one class, the same each time. If not, AGAINST gets the names that it isn't
// for, of all the combinations; without AGAINST the first is enough.
static int falls(const EHAppState *app, Creation *c, const Choices *all, const EHJSON *only, const Skipped *skipped, Names *against, char *why, size_t size) {
    enum { MaxCombinations = 4096 };
    const EHJSON *now[EHMaxPreferences + HandlerCount], *class = NULL, *other = NULL;
    Names bad = {.count = 0}, unsure = {.count = 0};
    const char *outcome = NULL;
    int done = 0;
    for (size_t i = 0; i < all->count; i++) now[i] = EHJSONFirst(all->at[i].list);
    for (int tried = 0; tried < MaxCombinations && !done; tried++) {
        Verdict v;
        for (size_t i = 0; i < all->count; i++) *all->at[i].to = once(now[i], all->at[i].noneIsUnset);
        judge(app, c, only, skipped, &v);
        if (!v.class) {
            // spec: defaultslib.py, classify -- one combination that no class takes decides, whatever can't be told of others
            int isUnsure = is(v.outcome, "unresolved");
            if (!against) return 0;
            noteAll(isUnsure ? &unsure : &bad, &v.names);
            if (!outcome || !isUnsure) outcome = v.outcome;
        } else if (!class) class = v.class;
        else if (class != v.class) other = v.class;
        size_t i = 0;
        while (i < all->count && !(now[i] = EHJSONNext(now[i]))) { now[i] = EHJSONFirst(all->at[i].list); i++; }
        done = i == all->count;
    }
    if (done && !outcome && !other) return 1;
    if (!against) return 0;
    for (size_t i = 0; (other || !done) && i < all->count; i++) note(&bad, all->at[i].name);
    noteAll(against, bad.count ? &bad : &unsure);
    if (!done) return EHRefused(why, size, "of more than %d combinations of values", MaxCombinations);
    if (!outcome) return EHRefused(why, size, "in %s or in %s", text(class, "id"), text(other, "id"));
    char names[300] = "";
    for (size_t i = 0, n = 0; i < against->count && n < sizeof names - 1; n = strlen(names), i++)
        snprintf(names + n, sizeof names - n, "%s%s", i ? ", " : "", against->at[i]);
    return EHRefused(why, size, "%s: %s", other ? "unsupported" : outcome, names);
}

static int configuration(const EHAppState *app, const EHJSON *record, Names *against, char *why, size_t size) {
    Creation c;
    Choices all;
    const char *kind = EHCreationKind(record);
    int inherits = is(kind, "webview") || is(kind, "window-open");
    take(app, record, inherits ? All : NotTheTables, &c, &all);
    if (falls(app, &c, &all, NULL, NULL, against, why, size)) return 1;
    // a default may have been corrected since the conversion, and may be from an opener or a page that the record doesn't
    // have, so the check at creation decides those. With the same content there is nothing that was corrected
    if (!inherits || EHReceiptContent(app->receipt) >= EHContentNumber(app->content)) return 0;
    Skipped skipped;
    memset(&skipped, 1, sizeof skipped);
    for (const EHJSON *m = EHJSONFirst(EHCreationValues(record)); m; m = EHJSONNext(m)) {
        size_t i = place(app, EHJSONKey(m));
        if (i < app->count) skipped.at[i] = (unsigned char)isTheTables(app, i, EHRecordedValue(m));
    }
    take(app, record, NotTheTablesIsolation, &c, &all);
    for (const EHJSON *class = EHJSONFirst(app->classes); class; class = EHJSONNext(class))
        if (falls(app, &c, &all, class, &skipped, NULL, NULL, 0)) return 1;
    return 0;
}

static int byText(const void *a, const void *b) { return strcmp(*(const char *const *)a, *(const char *const *)b); }

// Those of NAMES that are preferences, in order: the others are handlers, kinds and what a content lacks.
static EHJSON *preferencesOf(const EHAppState *app, const Names *names) {
    const EHJSON *known = field(EHContentFile(app->content, "preferences.json"), "preferences");
    Names out = {.count = 0};
    EHText t = {0};
    for (size_t i = 0; i < names->count; i++) if (EHNamed(known, names->at[i])) note(&out, names->at[i]);
    qsort(out.at, out.count, sizeof *out.at, byText);
    list(&t, "[", &out);
    EHJSON *value = t.failed ? NULL : EHJSONParse(t.text, t.length, 1, NULL, 0);
    free(t.text);
    return value;
}

int EHAcceptConfigurations(const EHContent *content, const EHReceipt *receipt, const char **kind, EHJSON **preferences, char *why, size_t size) {
    if (why && size) why[0] = 0;
    *kind = NULL;
    *preferences = NULL;
    EHAppState *app = EHAppStateMake(content, receipt);
    if (!app) return EHRefused(why, size, "configurations: there is no receipt, or no memory");
    int ok = 1;
    for (const EHJSON *r = EHJSONFirst(EHReceiptCreations(receipt)); ok && r; r = EHJSONNext(r)) {
        char what[400];
        Names against = {.count = 0};
        ok = configuration(app, r, &against, what, sizeof what);
        if (ok) continue;
        *preferences = preferencesOf(app, &against);
        *kind = EHCreationKind(r);
        EHRefused(why, size, "configurations: a %s at %.200s is %s", *kind, EHCreationPath(r), what);
    }
    EHAppStateFree(app);
    return ok;
}

EHJSON *EHAcceptExplain(const EHAppState *app, const EHJSON *creation, char *why, size_t size) {
    Creation c;
    Verdict v;
    if (!app) { EHRefused(why, size, "there is no receipt to compare with"); return NULL; }
    if (!readCreation(app, creation, &c, why, size)) return NULL;
    judge(app, &c, NULL, NULL, &v);
    EHJSON *effective = effectiveOf(app, &v.real, why, size);
    if (!effective) return NULL;
    Names unread = {.count = 0}, decided = {.count = 0};
    for (size_t i = 0; i < app->count; i++) {
        if (v.real.at[i] == UNREAD) note(&unread, nameAt(app, i));
        if (c.decided[i]) note(&decided, nameAt(app, i));
    }
    EHText t = {0};
    EHTextAdd(&t, "{\"class\":");
    EHTextValue(&t, v.class ? field(v.class, "id") : &EHJSONNull);
    EHTextAdd(&t, ",\"effective\":");
    EHTextValue(&t, effective);
    EHTextAdd(&t, ",\"outcome\":");
    EHTextString(&t, v.outcome);
    list(&t, ",\"names\":[", &v.names);
    list(&t, ",\"unread\":[", &unread);
    list(&t, ",\"decided\":[", &decided);
    EHTextAdd(&t, "}");
    EHJSONFree(effective);
    EHJSON *out = NULL;
    if (t.failed) EHRefused(why, size, "no memory");
    else out = EHJSONParse(t.text, t.length, 0, why, size);
    free(t.text);
    return out;
}
