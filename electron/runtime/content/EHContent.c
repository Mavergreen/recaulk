#define _DEFAULT_SOURCE         // O_CLOEXEC, O_NOFOLLOW and opendir, under -std=c11 on Linux
#include "EHContent.h"
#include "EHReceipt.h"
#include "EHShape.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

enum { Aliases, Classes, Constraints, Manifest, Defaults, Inventory, Preferences, Requirements, Runtime, Vocabulary, FileCount };
static const char *const FileNames[FileCount] = {"aliases.json", "classes.json", "constraints.json", "content.json",
    "defaults-table.json", "inventory.json", "preferences.json", "requirements.json", "runtime.json", "vocabulary.json"};

struct EHContent {
    EHJSON *files[FileCount];
    const EHJSON **entries;         // the inventory's, by id
    size_t entryCount;
    int64_t number;
};

typedef struct { const char *bytes; size_t length; } Bytes;

// spec: FIPS 180-4, 6.2
static uint32_t turn(uint32_t x, int n) { return x >> n | x << (32 - n); }

static void hash(uint32_t state[8], const unsigned char *block) {
    static const uint32_t k[64] = {
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01,
        0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
        0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
        0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116, 0x1e376c08,
        0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2};
    uint32_t w[64], s[8];
    for (int i = 0; i < 16; i++)
        w[i] = (uint32_t)block[4 * i] << 24 | (uint32_t)block[4 * i + 1] << 16 | (uint32_t)block[4 * i + 2] << 8 | block[4 * i + 3];
    for (int i = 16; i < 64; i++)
        w[i] = w[i - 16] + (turn(w[i - 15], 7) ^ turn(w[i - 15], 18) ^ w[i - 15] >> 3) + w[i - 7] +
               (turn(w[i - 2], 17) ^ turn(w[i - 2], 19) ^ w[i - 2] >> 10);
    memcpy(s, state, sizeof s);
    for (int i = 0; i < 64; i++) {
        uint32_t a = s[7] + (turn(s[4], 6) ^ turn(s[4], 11) ^ turn(s[4], 25)) + ((s[4] & s[5]) ^ (~s[4] & s[6])) + k[i] + w[i];
        uint32_t b = (turn(s[0], 2) ^ turn(s[0], 13) ^ turn(s[0], 22)) + ((s[0] & s[1]) ^ (s[0] & s[2]) ^ (s[1] & s[2]));
        memmove(s + 1, s, 7 * sizeof *s);
        s[4] += a;
        s[0] = a + b;
    }
    for (int i = 0; i < 8; i++) state[i] += s[i];
}

void EHSHA256(const void *bytes, size_t length, char hex[65]) {
    uint32_t state[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
    const unsigned char *at = bytes;
    size_t left = length;
    for (; left >= 64; at += 64, left -= 64) hash(state, at);
    unsigned char last[128] = {0};
    if (left) memcpy(last, at, left);
    last[left] = 0x80;
    size_t end = left < 56 ? 64 : 128;
    for (int i = 0; i < 8; i++) last[end - 1 - (size_t)i] = (unsigned char)((uint64_t)length * 8 >> (8 * i));
    hash(state, last);
    if (end == 128) hash(state, last + 64);
    for (int i = 0; i < 64; i++) hex[i] = "0123456789abcdef"[state[i / 8] >> (28 - 4 * (i % 8)) & 15];
    hex[64] = 0;
}

char *EHReadFile(const char *path, size_t limit, size_t *length, char *why, size_t size) {
    // O_NONBLOCK: a FIFO would otherwise wait for a writer
    int f = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (f < 0) { EHRefused(why, size, "%s", strerror(errno)); return NULL; }
    struct stat s;
    char *bytes = NULL;
    size_t got = 0;
    if (fstat(f, &s) || !S_ISREG(s.st_mode)) EHRefused(why, size, "it is not a file");
    else if (s.st_size < 0 || (uintmax_t)s.st_size > limit) EHRefused(why, size, "it is longer than %zu bytes", limit);
    else if (!(bytes = malloc((size_t)s.st_size + 1))) EHRefused(why, size, "no memory");
    else {
        // one byte more than its size, so a file that grows is seen
        for (ssize_t n; got <= (size_t)s.st_size; got += (size_t)n) {
            n = read(f, bytes + got, (size_t)s.st_size + 1 - got);
            if (n < 0 && errno == EINTR) { n = 0; continue; }
            if (n <= 0) break;
        }
        if (got != (size_t)s.st_size) {
            EHRefused(why, size, "it changed while it was read, or could not be read");
            free(bytes);
            bytes = NULL;
        }
    }
    close(f);
    *length = bytes ? got : 0;
    return bytes;
}

const EHJSON *EHNamed(const EHJSON *list, const char *name) {
    for (const EHJSON *i = EHJSONFirst(list); i; i = EHJSONNext(i)) {
        const char *n = EHJSONString(EHJSONMember(i, "name"));
        if (n && !strcmp(n, name)) return i;
    }
    return NULL;
}

int EHHas(const EHJSON *list, const char *string) {
    if (EHJSONTypeOf(list) != EHJSONIsArray) return 0;
    for (const EHJSON *i = EHJSONFirst(list); i; i = EHJSONNext(i))
        if (EHJSONString(i) && !strcmp(EHJSONString(i), string)) return 1;
    return 0;
}

int EHKeys(const EHJSON *object, const char *names) {
    if (EHJSONTypeOf(object) != EHJSONIsObject) return 0;
    for (const EHJSON *m = EHJSONFirst(object); m; m = EHJSONNext(m)) {
        size_t n = strlen(EHJSONKey(m));
        if (!n || strncmp(names, EHJSONKey(m), n) || (names[n] && names[n] != ' ')) return 0;
        names += n + (names[n] == ' ');
    }
    return !*names;
}

int EHIsSet(const EHJSON *list) {
    if (EHJSONTypeOf(list) != EHJSONIsArray) return 0;
    const char *before = NULL;
    // UTF-8's byte order is the code points'
    for (const EHJSON *i = EHJSONFirst(list); i; i = EHJSONNext(i)) {
        const char *s = EHJSONString(i);
        if (!s || (before && strcmp(before, s) >= 0)) return 0;
        before = s;
    }
    return 1;
}

static int isDigit(char c) { return c >= '0' && c <= '9'; }
static int isLetter(char c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'); }

int EHIsPrivileges(const char *item) {
    if (!strcmp(item, "built-in")) return 1;
    const char *before = NULL;
    size_t length = 0;
    int none = 0, count = 0;
    for (const char *at = item;; at++) {
        size_t n = 0;
        while (isLetter(at[n])) n++;
        if (!n || (at[n] && at[n] != '+')) return 0;
        if (before) {
            int order = strncmp(before, at, length < n ? length : n);
            if (order > 0 || (!order && length >= n)) return 0;
        }
        none |= n == 4 && !strncmp(at, "none", 4);
        count++;
        before = at;
        length = n;
        at += n;
        if (!*at) return !none || count == 1;
    }
}

// One identifier of a version: how long it is, or 0. A number has no leading zero.
static size_t identifier(const char *at, int *number) {
    size_t n = 0;
    *number = 1;
    for (; isDigit(at[n]) || isLetter(at[n]) || at[n] == '-'; n++)
        if (!isDigit(at[n])) *number = 0;
    return *number && n > 1 && at[0] == '0' ? 0 : n;
}

int EHIsVersion(const char *text) {
    if (!text) return 0;
    int number;
    for (int part = 0; part < 3; part++) {
        size_t n = 0;
        while (isDigit(text[n])) n++;
        if (!n || (n > 1 && text[0] == '0')) return 0;
        text += n;
        if (part < 2 && *text++ != '.') return 0;
    }
    if (!*text) return 1;
    if (*text != '-') return 0;
    do {
        size_t n = identifier(++text, &number);
        if (!n) return 0;
        text += n;
    } while (*text == '.');
    return !*text;
}

static int bytesOrder(const char *a, size_t x, const char *b, size_t y, int number) {
    if (number && x != y) return x < y ? -1 : 1;
    int order = memcmp(a, b, x < y ? x : y);
    return order ? order : x < y ? -1 : x > y;
}

int EHVersionOrder(const char *a, const char *b) {
    for (int part = 0; part < 3; part++) {
        size_t x = 0, y = 0;
        while (isDigit(a[x])) x++;
        while (isDigit(b[y])) y++;
        int order = bytesOrder(a, x, b, y, 1);
        if (order) return order;
        a += x + (part < 2);
        b += y + (part < 2);
    }
    if (!*a || !*b) return !!*b - !!*a;
    for (;;) {
        int m, n;
        size_t x = identifier(++a, &m), y = identifier(++b, &n);
        if (m != n) return m ? -1 : 1;
        int order = bytesOrder(a, x, b, y, m);
        if (order) return order;
        a += x;
        b += y;
        if (!*a || !*b) return !!*a - !!*b;
    }
}

int EHSameMajor(const char *a, const char *b) {
    size_t n = strcspn(a, ".");
    return n == strcspn(b, ".") && !strncmp(a, b, n);
}

int EHIsRanges(const EHJSON *list) {
    const char *before = NULL;
    if (EHJSONTypeOf(list) != EHJSONIsArray || !EHJSONCount(list)) return 0;
    for (const EHJSON *r = EHJSONFirst(list); r; r = EHJSONNext(r)) {
        const EHJSON *last = EHJSONNext(EHJSONFirst(r));
        const char *from = EHJSONString(EHJSONFirst(r)), *to = EHJSONString(last);
        if (EHJSONTypeOf(r) != EHJSONIsArray || EHJSONCount(r) != 2 || !EHIsVersion(from)) return 0;
        if (r != EHJSONFirst(list) && (!before || EHVersionOrder(from, before) <= 0)) return 0;
        if (EHJSONTypeOf(last) != EHJSONIsNull && (!EHIsVersion(to) || EHVersionOrder(to, from) <= 0)) return 0;
        before = to;
    }
    return 1;
}

int EHInRanges(const EHJSON *ranges, const char *version) {
    for (const EHJSON *r = EHJSONFirst(ranges); r; r = EHJSONNext(r)) {
        const char *to = EHJSONString(EHJSONNext(EHJSONFirst(r)));
        if (EHVersionOrder(EHJSONString(EHJSONFirst(r)), version) <= 0 && (!to || EHVersionOrder(version, to) < 0)) return 1;
    }
    return 0;
}

const EHJSON *EHContentRow(const EHContent *content, const char *version) {
    if (!content || !EHIsVersion(version)) return NULL;
    const EHJSON *rows = EHJSONMember(content->files[Defaults], "versions");
    for (const EHJSON *row = EHJSONFirst(rows); row; row = EHJSONNext(row))
        if (EHInRanges(EHJSONMember(row, "electron"), version)) return row;
    return NULL;
}

const char *EHContentPreferenceClass(const EHContent *content, const char *name) {
    return EHJSONString(EHJSONMember(EHNamed(EHJSONMember(content->files[Preferences], "preferences"), name), "class"));
}

const EHJSON *EHContentFile(const EHContent *content, const char *name) {
    for (int i = 0; i < FileCount; i++) if (!strcmp(FileNames[i], name)) return content->files[i];
    return NULL;
}

int64_t EHContentNumber(const EHContent *content) { return content->number; }
const EHJSON *EHContentRequirements(const EHContent *content) { return content->files[Requirements]; }

const EHJSON *EHContentVocabulary(const EHContent *content) { return EHJSONMember(content->files[Vocabulary], "entries"); }

const EHJSON *EHContentAdaptation(const EHContent *content, const char *name) {
    return EHNamed(EHContentVocabulary(content), name);
}

int EHContentFits(const EHContent *content, const char *id, const char *world) {
    // spec: grammar.md "Contexts" -- the page's own world is the context renderer
    const char *wanted = strcmp(world, "page") ? world : "renderer", *context = strchr(id, '@'), *at = strchr(id, ':') + 1;
    if (context) return !strcmp(context + 1, wanted);
    if (!strncmp(id, "cap:", 4)) return 1;
    size_t n = strcspn(at, ".#");
    for (const EHJSON *o = EHJSONFirst(EHJSONMember(content->files[Inventory], "owners")); o; o = EHJSONNext(o)) {
        const char *name = EHJSONString(EHJSONMember(o, "name")), *bare = EHJSONString(EHJSONMember(o, "bare_context"));
        if (strlen(name) == n && !strncmp(name, at, n)) return bare && !strcmp(bare, wanted);
    }
    return 0;
}

static int byId(const void *id, const void *entry) {
    return strcmp(id, EHJSONString(EHJSONMember(*(const EHJSON *const *)entry, "id")));
}

const EHJSON *EHContentEntry(const EHContent *content, const char *id) {
    const EHJSON *const *e = bsearch(id, content->entries, content->entryCount, sizeof *content->entries, byId);
    return e ? *e : NULL;
}

const char *EHContentStatus(const EHContent *content, const char *id, const char *version) {
    const EHJSON *e = EHContentEntry(content, id);
    return e && EHInRanges(EHJSONMember(e, "electron"), version) ? EHJSONString(EHJSONMember(e, "status")) : NULL;
}

int EHContentKnows(const EHContent *content, const char *sort, const char *name) {
    const EHJSON *constraints = content->files[Constraints];
    if (!strcmp(sort, "inventory-id")) return EHContentEntry(content, name) != NULL;
    if (!strcmp(sort, "preference")) return strcmp(name, "session") && EHContentPreferenceClass(content, name);
    if (!strcmp(sort, "app-record")) return EHJSONMember(EHJSONMember(constraints, "app"), name) != NULL;
    if (!strcmp(sort, "creation")) return EHHas(EHJSONMember(constraints, "creations"), name);
    if (!strcmp(sort, "capability")) return EHNamed(EHJSONMember(content->files[Requirements], "capabilities"), name) != NULL;
    if (!strcmp(sort, "vocabulary")) return EHContentAdaptation(content, name) != NULL;
    if (!strcmp(sort, "fuse")) return EHIsFuse(name);
    if (!strcmp(sort, "class")) {
        for (const EHJSON *x = EHJSONFirst(EHJSONMember(content->files[Classes], "classes")); x; x = EHJSONNext(x))
            if (!strcmp(EHJSONString(EHJSONMember(x, "id")), name)) return 1;
        return 0;
    }
    if (strcmp(sort, "attribute")) return 0;
    for (const EHJSON *v = EHJSONFirst(EHJSONMember(content->files[Defaults], "versions")); v; v = EHJSONNext(v))
        if (EHNamed(EHJSONMember(EHJSONMember(v, "webview"), "attributes"), name)) return 1;
    return !strcmp(name, "webpreferences");
}

// spec: grammar.md "Test references" -- a fixture's slug is a kind of creation, or starts with one and a "-"
static int fixtureFor(const EHJSON *references, const char *kind) {
    size_t n = strlen(kind);
    for (const EHJSON *i = EHJSONFirst(references); i; i = EHJSONNext(i)) {
        const char *slug = EHJSONString(i) ? strchr(EHJSONString(i), '#') : NULL;
        if (slug && !strncmp(slug + 1, kind, n) && (!slug[1 + n] || slug[1 + n] == '-' || slug[1 + n] == '@')) return 1;
    }
    return 0;
}

int EHEnforces(const EHJSON *class, const char *kind) {
    const EHJSON *f = EHJSONMember(class, "fixtures");
    return EHHas(EHJSONMember(class, "creations"), kind) && fixtureFor(EHJSONMember(f, "negative"), kind) &&
           fixtureFor(EHJSONMember(f, "positive"), kind);
}

// spec: electron/content/contentlib.py -- the validator is the builder's and Drydock's. This one checks what the
//       acceptance relies on: a field that it reads and that is missing or another type refuses here, and never reads as
//       "no constraint"
static int constraint(const EHJSON *k) {
    const char *kind = EHJSONString(EHJSONMember(k, "kind"));
    if (!kind) return 0;
    if (!strcmp(kind, "any") || !strcmp(kind, "none")) return EHKeys(k, "kind");
    if (!strcmp(kind, "partition")) return EHKeys(k, "allowed kind") && EHIsSet(EHJSONMember(k, "allowed"));
    if (!strcmp(kind, "subset")) return EHKeys(k, "kind values") && EHIsSet(EHJSONMember(k, "values"));
    if (!strcmp(kind, "one-of")) return EHKeys(k, "kind values") && EHJSONTypeOf(EHJSONMember(k, "values")) == EHJSONIsArray;
    return !strcmp(kind, "equals") && EHKeys(k, "kind value");
}

static const char Records[] = "{\"app\":{\"enable_sandbox\":\"boolean\",\"fuses\":\"strings\",\"remote_package\":\"boolean\","
    "\"scheme_privileges\":\"strings\",\"session_preloads\":\"boolean\",\"switches\":\"strings\",\"web_contents_created\":\"boolean\","
    "\"will_attach_webview\":\"boolean\"},\"creations\":[\"browser-view\",\"browser-window\",\"utility-process\",\"web-contents-view\","
    "\"webview\",\"window-open\"],\"handlers\":{\"navigation\":\"boolean\",\"permission\":\"boolean\",\"window_open\":\"boolean\"},"
    "\"provenance\":[\"default\",\"enforced\",\"explicit\",\"unresolved\"]}";

static int constraints(const EHJSON *file, char *why, size_t size) {
    EHJSON *own = EHJSONParse(Records, sizeof Records - 1, 1, why, size);
    if (!own) return 0;
    int ok = EHKeys(file, "app content creations handlers interface kinds provenance");
    for (const EHJSON *m = EHJSONFirst(own); ok && m; m = EHJSONNext(m)) ok = EHJSONSame(m, EHJSONMember(file, EHJSONKey(m)));
    EHJSONFree(own);
    if (!ok) return EHRefused(why, size, "constraints.json's records are not this reader's");
    static const char *const kinds[] = {"any", "equals", "none", "one-of", "partition", "subset"};
    const EHJSON *k = EHJSONFirst(EHJSONMember(file, "kinds"));
    for (size_t i = 0; i < 6; i++, k = EHJSONNext(k)) {
        const char *kind = EHJSONString(EHJSONMember(k, "kind"));
        if (!kind || strcmp(kind, kinds[i])) k = NULL;
        if (!k) return EHRefused(why, size, "constraints.json's kinds are not this reader's");
    }
    return !k || EHRefused(why, size, "constraints.json's kinds are not this reader's");
}

static int preferences(const EHJSON *file, char *why, size_t size) {
    const char *before = "";
    for (const EHJSON *p = EHJSONFirst(EHJSONMember(file, "preferences")); p; p = EHJSONNext(p)) {
        const char *name = EHJSONString(EHJSONMember(p, "name")), *class = EHJSONString(EHJSONMember(p, "class"));
        if (!EHKeys(p, "class electron name") || !name || !class || strcmp(before, name) >= 0 || !EHIsRanges(EHJSONMember(p, "electron")) ||
            (strcmp(class, "constrained") && strcmp(class, "inert") && strcmp(class, "isolation")))
            return EHRefused(why, size, "preferences.json: %s is not a preference", name ? name : "something");
        // the acceptance reads these three in a way of their own
        if ((!strcmp(name, "partition") || !strcmp(name, "preload") || !strcmp(name, "session")) && strcmp(class, "constrained"))
            return EHRefused(why, size, "preferences.json: %s is %s", name, class);
        before = name;
    }
    return 1;
}

static int allConstraints(const EHJSON *object) {
    for (const EHJSON *k = EHJSONFirst(object); k; k = EHJSONNext(k)) if (!constraint(k)) return 0;
    return 1;
}

static int sameKeys(const EHJSON *a, const EHJSON *b) {
    const EHJSON *x = EHJSONFirst(a), *y = EHJSONFirst(b);
    for (; x && y; x = EHJSONNext(x), y = EHJSONNext(y)) if (strcmp(EHJSONKey(x), EHJSONKey(y))) return 0;
    return EHJSONTypeOf(a) == EHJSONIsObject && !x && !y;
}

// The preferences that a class has a constraint for: every constrained one but the four that have a field of their own.
static int classesPreferences(const EHContent *c, const EHJSON *given) {
    const EHJSON *k = EHJSONFirst(given);
    for (const EHJSON *p = EHJSONFirst(EHJSONMember(c->files[Preferences], "preferences")); p; p = EHJSONNext(p)) {
        const char *name = EHJSONString(EHJSONMember(p, "name"));
        if (strcmp(EHJSONString(EHJSONMember(p, "class")), "constrained") || !strcmp(name, "enableRemoteModule") ||
            !strcmp(name, "partition") || !strcmp(name, "preload") || !strcmp(name, "session")) continue;
        if (!k || strcmp(EHJSONKey(k), name)) return 0;
        k = EHJSONNext(k);
    }
    return EHJSONTypeOf(given) == EHJSONIsObject && !k;
}

static int oneClass(const EHContent *c, const EHJSON *x) {
    if (!EHKeys(x, "app creations fixtures handlers id partition preferences preload remote worlds")) return 0;
    const EHJSON *app = EHJSONMember(x, "app"), *handlers = EHJSONMember(x, "handlers"), *fixtures = EHJSONMember(x, "fixtures"),
                 *preload = EHJSONMember(x, "preload"), *remote = EHJSONMember(x, "remote");
    const char *id = EHJSONString(EHJSONMember(x, "id")), *switches = EHJSONString(EHJSONMember(EHJSONMember(app, "switches"), "kind"));
    const char *unavailable = EHJSONString(EHJSONMember(remote, "value"));
    return id && *id && strlen(id) <= EHMaxClassId && EHIsSet(EHJSONMember(x, "creations")) &&
           EHKeys(fixtures, "negative positive") && EHIsSet(EHJSONMember(fixtures, "negative")) &&
           EHIsSet(EHJSONMember(fixtures, "positive")) && sameKeys(app, EHJSONMember(c->files[Constraints], "app")) &&
           sameKeys(handlers, EHJSONMember(c->files[Constraints], "handlers")) &&
           classesPreferences(c, EHJSONMember(x, "preferences")) && allConstraints(app) && allConstraints(handlers) &&
           allConstraints(EHJSONMember(x, "preferences")) && constraint(EHJSONMember(x, "partition")) &&
           (EHJSONTypeOf(preload) == EHJSONIsNull || EHKeys(preload, "frames surface")) &&
           // spec: grammar.md "Switches whose names cannot be read" -- `any` would let every switch past the call's check
           switches && (!strcmp(switches, "none") || !strcmp(switches, "subset")) && constraint(remote) && unavailable &&
           !strcmp(unavailable, "unavailable");
}

// spec: contentlib._finite -- the values that meet a constraint, or how many: -1 where they cannot be listed
static int finite(const EHJSON *k, const EHJSON *values[], int room) {
    const char *kind = EHJSONString(EHJSONMember(k, "kind"));
    int n = 0;
    if (!strcmp(kind, "none")) {
        values[n++] = &EHJSONFalse;
        values[n++] = &EHJSONNull;
        values[n++] = NULL;             // stands for []
        return n;
    }
    if (!strcmp(kind, "equals")) { values[0] = EHJSONMember(k, "value"); return 1; }
    const EHJSON *list = !strcmp(kind, "one-of") ? EHJSONMember(k, "values") : !strcmp(kind, "partition") ? EHJSONMember(k, "allowed") : NULL;
    if (!list || EHJSONCount(list) > (size_t)room) return -1;
    for (const EHJSON *i = EHJSONFirst(list); i; i = EHJSONNext(i)) values[n++] = i;
    return n;
}

static int apart(const EHJSON *a, const EHJSON *b) {
    const EHJSON *x[64], *y[64];
    int m = finite(a, x, 64), n = finite(b, y, 64);
    for (int i = 0; i < m; i++)
        for (int j = 0; j < n; j++)
            if (x[i] && y[j] ? EHJSONSame(x[i], y[j]) : x[i] == y[j]) return 0;
    return m >= 0 && n >= 0;
}

static int allApart(const EHJSON *a, const EHJSON *b) {
    for (const EHJSON *k = EHJSONFirst(a); k; k = EHJSONNext(k)) if (apart(k, EHJSONMember(b, EHJSONKey(k)))) return 1;
    return 0;
}

static int disjoint(const EHJSON *a, const EHJSON *b) {
    static const char *const parts[] = {"app", "handlers", "preferences"};
    if (apart(EHJSONMember(a, "partition"), EHJSONMember(b, "partition"))) return 1;
    for (int i = 0; i < 3; i++) if (allApart(EHJSONMember(a, parts[i]), EHJSONMember(b, parts[i]))) return 1;
    if ((EHJSONTypeOf(EHJSONMember(a, "preload")) == EHJSONIsNull) != (EHJSONTypeOf(EHJSONMember(b, "preload")) == EHJSONIsNull)) return 1;
    for (const EHJSON *k = EHJSONFirst(EHJSONMember(a, "creations")); k; k = EHJSONNext(k))
        if (EHHas(EHJSONMember(b, "creations"), EHJSONString(k))) return 0;
    return 1;
}

static int classes(const EHContent *c, char *why, size_t size) {
    const EHJSON *file = c->files[Classes], *refused = EHJSONMember(file, "always_refused"), *all = EHJSONMember(file, "classes");
    if (!EHKeys(file, "always_refused classes content interface") || EHJSONTypeOf(all) != EHJSONIsArray || !EHIsSet(refused))
        return EHRefused(why, size, "classes.json is not a list of classes");
    const char *before = "";
    for (const EHJSON *x = EHJSONFirst(all); x; x = EHJSONNext(x)) {
        const char *id = EHJSONString(EHJSONMember(x, "id"));
        if (!oneClass(c, x) || strcmp(before, id) >= 0) return EHRefused(why, size, "classes.json: %s is not a class", id ? id : "something");
        before = id;
        for (const EHJSON *y = EHJSONFirst(all); y != x; y = EHJSONNext(y))
            if (!disjoint(y, x)) return EHRefused(why, size, "a configuration could fall in both %s and %s", EHJSONString(EHJSONMember(y, "id")), id);
        for (const EHJSON *k = EHJSONFirst(refused); k; k = EHJSONNext(k))
            if (EHEnforces(x, EHJSONString(k))) return EHRefused(why, size, "%s is always refused, and %s covers it", EHJSONString(k), id);
    }
    for (const EHJSON *k = EHJSONFirst(refused); k; k = EHJSONNext(k))
        if (!strcmp(EHJSONString(k), "browser-window") || !EHHas(EHJSONMember(c->files[Constraints], "creations"), EHJSONString(k)))
            return EHRefused(why, size, "%s cannot be always refused", EHJSONString(k));
    return 1;
}

static int conditions(const EHContent *c, const EHJSON *row, const EHJSON *list) {
    if (EHJSONTypeOf(list) != EHJSONIsArray || !EHJSONCount(list)) return 0;
    for (const EHJSON *k = EHJSONFirst(list); k; k = EHJSONNext(k)) {
        const char *name = EHJSONString(EHJSONMember(k, "name"));
        const char *type = name ? EHJSONString(EHJSONMember(EHJSONMember(c->files[Constraints], "app"), name)) : NULL;
        if (!name || EHJSONTypeOf(EHJSONMember(k, "in")) != EHJSONIsArray ||
            (!EHNamed(EHJSONMember(row, "preferences"), name) && (!type || strcmp(type, "boolean")))) return 0;
    }
    return 1;
}

static int allNamed(const EHJSON *row, const EHJSON *object) {
    for (const EHJSON *m = EHJSONFirst(object); m; m = EHJSONNext(m)) if (!EHNamed(EHJSONMember(row, "preferences"), EHJSONKey(m))) return 0;
    return EHJSONTypeOf(object) == EHJSONIsObject && EHJSONCount(object);
}

static int opened(const EHJSON *row, const EHJSON *o) {
    const char *base = EHJSONString(EHJSONMember(o, "base")), *session = EHJSONString(EHJSONMember(o, "session"));
    if (!EHKeys(o, "base features handlers inherit session sources") || !base || !session || !EHIsSet(EHJSONMember(o, "features")) ||
        (strcmp(base, "features") && strcmp(base, "opener")) || (strcmp(session, "opener") && strcmp(session, "own")) ||
        EHJSONTypeOf(EHJSONMember(o, "handlers")) != EHJSONIsArray || EHJSONTypeOf(EHJSONMember(o, "inherit")) != EHJSONIsArray) return 0;
    for (const EHJSON *f = EHJSONFirst(EHJSONMember(o, "features")); f; f = EHJSONNext(f))
        if (!EHNamed(EHJSONMember(row, "preferences"), EHJSONString(f))) return 0;
    for (const EHJSON *h = EHJSONFirst(EHJSONMember(o, "handlers")); h; h = EHJSONNext(h))
        if (!EHJSONString(EHJSONMember(h, "name")) || EHJSONTypeOf(EHJSONMember(h, "preferences")) != EHJSONIsBoolean) return 0;
    for (const EHJSON *i = EHJSONFirst(EHJSONMember(o, "inherit")); i; i = EHJSONNext(i)) {
        const char *name = EHJSONString(EHJSONMember(i, "name"));
        if (!name || !EHJSONMember(i, "value") || !EHNamed(EHJSONMember(row, "preferences"), name)) return 0;
    }
    return 1;
}

// spec: receiptlib.py, Content -- a receipt has no value of another type, so nothing may be decided by one
static int isRecordable(const EHContent *c, const EHJSON *p) {
    const char *name = EHJSONString(EHJSONMember(p, "name"));
    if (!strcmp(name, "session") || !strcmp(EHContentPreferenceClass(c, name), "inert")) return 1;
    for (const EHJSON *t = EHJSONFirst(EHJSONMember(p, "types")); t; t = EHJSONNext(t))
        if (strcmp(EHJSONString(t), "boolean") && strcmp(EHJSONString(t), "string")) return 0;
    return 1;
}

static int attributes(const EHJSON *list) {
    static const char *const values[] = {"file-url", "flag", "inverted-flag", "text", "unless-false"};
    const char *before = "";
    for (const EHJSON *a = EHJSONFirst(list); a; a = EHJSONNext(a)) {
        const char *name = EHJSONString(EHJSONMember(a, "name")), *value = EHJSONString(EHJSONMember(a, "value"));
        int known = 0;
        for (int i = 0; value && i < 5; i++) known |= !strcmp(value, values[i]);
        if (!known || !name || strcmp(before, name) >= 0) return 0;
        before = name;
    }
    return EHJSONTypeOf(list) == EHJSONIsArray;
}

static int oneRow(const EHContent *c, const EHJSON *row) {
    const EHJSON *all = EHJSONMember(row, "preferences"), *remote = EHJSONMember(EHJSONMember(row, "remote"), "preference");
    if (!EHKeys(row, "after_defaults app electron ignored link_open preferences remote webview window_open") ||
        !EHIsRanges(EHJSONMember(row, "electron")) || EHJSONTypeOf(all) != EHJSONIsArray || EHJSONCount(all) > EHMaxPreferences) return 0;
    const char *before = "";
    for (const EHJSON *p = EHJSONFirst(all); p; p = EHJSONNext(p)) {
        const char *name = EHJSONString(EHJSONMember(p, "name")), *null = EHJSONString(EHJSONMember(p, "null"));
        if (!EHKeys(p, "default name null source types when") || !name || !null || strcmp(before, name) >= 0 ||
            !EHContentPreferenceClass(c, name) || !EHIsSet(EHJSONMember(p, "types")) || EHJSONTypeOf(EHJSONMember(p, "when")) != EHJSONIsArray)
            return 0;
        if (!isRecordable(c, p)) return 0;
        before = name;
        for (const EHJSON *w = EHJSONFirst(EHJSONMember(p, "when")); w; w = EHJSONNext(w))
            if (!EHKeys(w, "default if source") || !conditions(c, row, EHJSONMember(w, "if"))) return 0;
    }
    // the four that the acceptance reads by name; it must also know whether each preference is ignored or not there
    if (!EHNamed(all, "partition") || !EHNamed(all, "preload") || !EHNamed(all, "session") || !EHNamed(all, "sandbox")) return 0;
    for (const EHJSON *i = EHJSONFirst(EHJSONMember(row, "ignored")); i; i = EHJSONNext(i)) {
        const char *name = EHJSONString(EHJSONMember(i, "name"));
        if (!name || EHNamed(all, name)) return 0;
    }
    for (const EHJSON *s = EHJSONFirst(EHJSONMember(row, "after_defaults")); s; s = EHJSONNext(s))
        if (!EHKeys(s, "if set source") || !conditions(c, row, EHJSONMember(s, "if")) || !allNamed(row, EHJSONMember(s, "set"))) return 0;
    // spec: grammar.md "App-wide records" -- app.enableSandbox() is the only one that changes a preference
    const EHJSON *step = EHJSONFirst(EHJSONMember(row, "app")), *set = EHJSONMember(step, "set");
    const char *called = EHJSONString(EHJSONMember(step, "if"));
    if (EHJSONCount(EHJSONMember(row, "app")) != 1 || !called || strcmp(called, "enable_sandbox") || !EHKeys(set, "sandbox") ||
        !EHJSONIs(EHJSONMember(set, "sandbox"), 1)) return 0;
    if (!remote || (EHJSONTypeOf(remote) != EHJSONIsNull && !EHJSONString(remote)) ||
        !EHNamed(all, "enableRemoteModule") != (EHJSONTypeOf(remote) == EHJSONIsNull) ||
        (EHJSONString(remote) && strcmp(EHJSONString(remote), "enableRemoteModule"))) return 0;
    return attributes(EHJSONMember(EHJSONMember(row, "webview"), "attributes")) && opened(row, EHJSONMember(row, "link_open")) && opened(row, EHJSONMember(row, "window_open"));
}

static int defaults(const EHContent *c, char *why, size_t size) {
    const EHJSON *table = c->files[Defaults], *format = EHJSONMember(table, "format"), *rows = EHJSONMember(table, "versions");
    if (!EHKeys(table, "format sources stand_in versions") || EHJSONInteger(format) != 1 || !EHJSONCount(rows))
        return EHRefused(why, size, "defaults-table.json is not a table of format 1");
    for (const EHJSON *row = EHJSONFirst(rows); row; row = EHJSONNext(row))
        if (!oneRow(c, row)) {
            const char *version = EHJSONString(EHJSONFirst(EHJSONFirst(EHJSONMember(row, "electron"))));
            return EHRefused(why, size, "defaults-table.json's row of %s is not one it can read", version ? version : "some version");
        }
    return 1;
}

static int inventory(EHContent *c, char *why, size_t size) {
    const EHJSON *all = EHJSONMember(c->files[Inventory], "entries");
    static const char statuses[] = "[\"full\",\"partial\",\"unavailable\",\"unverified\"]";
    EHJSON *known = EHJSONParse(statuses, sizeof statuses - 1, 1, why, size);
    c->entries = calloc(EHJSONCount(all) + 1, sizeof *c->entries);
    if (!known || !c->entries) { EHJSONFree(known); return EHRefused(why, size, "no memory"); }
    const char *before = "", *id = "";
    for (const EHJSON *e = EHJSONFirst(all); id && e; e = EHJSONNext(e)) {
        const char *status = EHJSONString(EHJSONMember(e, "status"));
        id = EHJSONString(EHJSONMember(e, "id"));
        if (!id || !status || strcmp(before, id) >= 0 || !EHHas(known, status) || !EHIsRanges(EHJSONMember(e, "electron"))) id = NULL;
        else c->entries[c->entryCount++] = e;
        before = id;
    }
    EHJSONFree(known);
    before = "";
    for (const EHJSON *o = EHJSONFirst(EHJSONMember(c->files[Inventory], "owners")); o; o = EHJSONNext(o)) {
        const char *name = EHJSONString(EHJSONMember(o, "name"));
        const EHJSON *bare = EHJSONMember(o, "bare_context");
        if (!name || strcmp(before, name) >= 0 || !bare || (!EHJSONString(bare) && EHJSONTypeOf(bare) != EHJSONIsNull))
            return EHRefused(why, size, "inventory.json: an owner is not one it can read, or is out of order");
        before = name;
    }
    return id && c->entryCount ? 1 : EHRefused(why, size, "inventory.json: an entry is not one it can read, or is out of order");
}

// spec: contentlib.parse_test_ref
static int isTestReference(const char *text) {
    static const char inName[] = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-", inSlug[] = "abcdefghijklmnopqrstuvwxyz0123456789";
    if (strncmp(text, "recaulk:", 8) && strncmp(text, "drydock:", 8)) return 0;
    const char *at = text + 7;
    do {
        size_t n = strspn(++at, inName);
        if (!n || (n == 1 && at[0] == '.') || (n == 2 && at[0] == '.' && at[1] == '.')) return 0;
        at += n;
    } while (*at == '/');
    if (*at != '#') return 0;
    do {
        size_t n = strspn(++at, inSlug);
        if (!n) return 0;
        at += n;
    } while (*at == '-');
    return !*at || (!strncmp(at, "@sha256:", 8) && strspn(at + 8, "0123456789abcdef") == 64 && !at[72]);
}

static int isShaped(const EHContent *c, int file, size_t length, char *why, size_t size) {
    const EHSchema *schema = file == Requirements ? &EHRequirementsSchema : &EHVocabularySchema;
    char what[300];
    if (length > (uint64_t)schema->bytes || !EHShapeFits(schema, c->files[file])) return EHRefused(why, size, "%s: file: it is over its limits", FileNames[file]);
    return EHShapeIs(schema, c->files[file], c, what, sizeof what) || EHRefused(why, size, "%s: shape: %s", FileNames[file], what);
}

int EHContentBeside(EHContent *c, const char *file, const char *bytes, size_t length, char *why, size_t size) {
    int which = !strcmp(file, FileNames[Requirements]) ? Requirements : Vocabulary;
    char what[300];
    EHJSON *value = strcmp(file, FileNames[which]) ? NULL : EHJSONParse(bytes, length, 0, what, sizeof what), *was = c->files[which];
    if (!value) return EHRefused(why, size, "%s is not one that can be put in place", file);
    c->files[which] = value;
    if (isShaped(c, which, length, why, size)) { EHJSONFree(was); return 1; }
    c->files[which] = was;
    EHJSONFree(value);
    return 0;
}

static int areTested(const EHJSON *list) {
    for (const EHJSON *i = EHJSONFirst(list); i; i = EHJSONNext(i)) if (!isTestReference(EHJSONString(EHJSONMember(i, "test")))) return 0;
    return 1;
}

// spec: receiptlib.read_requirements
static int requirements(const EHContent *c, size_t length, char *why, size_t size) {
    const EHJSON *file = c->files[Requirements], *nodes = EHJSONMember(file, "node"), *lowest = NULL;
    if (!isShaped(c, Requirements, length, why, size)) return 0;
    if (!areTested(EHJSONMember(file, "presentations")) || !areTested(EHJSONMember(file, "capabilities")))
        return EHRefused(why, size, "requirements.json: file: a test is not a test reference");
    for (const EHJSON *n = EHJSONFirst(nodes); n; n = EHJSONNext(n)) {
        const char *floor = EHJSONString(EHJSONMember(n, "floor"));
        for (const EHJSON *m = EHJSONFirst(nodes); m != n; m = EHJSONNext(m))
            if (EHSameMajor(floor, EHJSONString(EHJSONMember(m, "floor"))) || EHJSONSame(EHJSONMember(n, "modules"), EHJSONMember(m, "modules")))
                return EHRefused(why, size, "requirements.json: nodes: two are of one major version, or of one modules");
        if (!strcmp(EHJSONString(EHJSONMember(EHJSONMember(n, "cxx_runtime"), "product")), "system"))
            return EHRefused(why, size, "requirements.json: nodes: system is no product, and has no release");
        if (!lowest || EHVersionOrder(floor, EHJSONString(EHJSONMember(lowest, "floor"))) < 0) lowest = n;
    }
    return EHJSONSame(EHJSONMember(lowest, "cxx_runtime"), EHJSONMember(c->files[Runtime], "cxx_runtime")) ||
           EHRefused(why, size, "requirements.json: nodes: the lowest is not on runtime.json's C++ runtime");
}

// spec: receiptlib.read_vocabulary
static int vocabulary(const EHContent *c, size_t length, char *why, size_t size) {
    if (!isShaped(c, Vocabulary, length, why, size)) return 0;
    for (const EHJSON *e = EHJSONFirst(EHJSONMember(c->files[Vocabulary], "entries")); e; e = EHJSONNext(e)) {
        const EHJSON *parameters = EHJSONMember(e, "parameters");
        const char *name = EHJSONString(EHJSONMember(e, "name")), *world = EHJSONString(EHJSONMember(e, "world"));
        int fine = EHJSONInteger(EHJSONMember(e, "withdrawn")) <= c->number;
        for (const EHJSON *p = EHJSONFirst(parameters); p; p = EHJSONNext(p)) fine &= EHNamed(parameters, EHJSONString(EHJSONMember(p, "name"))) == p;
        for (const EHJSON *i = EHJSONFirst(EHJSONMember(e, "implements")); i; i = EHJSONNext(i)) fine &= EHContentFits(c, EHJSONString(i), world);
        for (const EHJSON *t = EHJSONFirst(EHJSONMember(e, "tests")); t; t = EHJSONNext(t)) fine &= isTestReference(EHJSONString(t));
        if (!fine)
            return EHRefused(why, size, "vocabulary.json: entries: %s has two parameters of one name, an id of another world, a wrong test, or a later withdrawn", name);
        if (strcmp(world, "main")) return EHRefused(why, size, "vocabulary.json: worlds: %s is in %s, where nothing is promised yet", name, world);
    }
    return 1;
}

static int numbers(EHContent *c, char *why, size_t size) {
    for (int i = 0; i < FileCount; i++) {
        const EHJSON *interface = EHJSONMember(c->files[i], "interface"), *content = EHJSONMember(c->files[i], "content");
        // the defaults table has neither: content.json pins it by its digest, and it has a format of its own
        if (i == Defaults) continue;
        if (!i) c->number = EHJSONInteger(content);
        if (EHJSONTypeOf(interface) != EHJSONIsInteger || EHJSONInteger(interface) != EHInterface || EHJSONTypeOf(content) != EHJSONIsInteger ||
            EHJSONInteger(content) != c->number || c->number < 0)
            return EHRefused(why, size, "%s is not of I = %d, C = %lld", FileNames[i], EHInterface, (long long)c->number);
    }
    return 1;
}

static int digests(const EHContent *c, const Bytes files[], char *why, size_t size) {
    const EHJSON *m = c->files[Manifest], *named = EHJSONMember(m, "files"), *table = EHJSONMember(m, "defaults_table");
    if (!EHKeys(m, "content defaults_table files interface") || EHJSONCount(named) != FileCount - 1)
        return EHRefused(why, size, "content.json does not name every file");
    for (int i = 0; i < FileCount; i++) {
        if (i == Manifest) continue;
        const char *want = EHJSONString(EHJSONMember(named, FileNames[i]));
        char is[65];
        EHSHA256(files[i].bytes, files[i].length, is);
        if (!want || strcmp(want, is)) return EHRefused(why, size, "%s is not the file content.json names", FileNames[i]);
        if (i == Defaults && (!EHJSONString(EHJSONMember(table, "sha256")) || strcmp(EHJSONString(EHJSONMember(table, "sha256")), is)))
            return EHRefused(why, size, "content.json's defaults_table is not the file it names");
    }
    return 1;
}

static EHContent *make(const Bytes files[], char *why, size_t size) {
    EHContent *c = calloc(1, sizeof *c);
    if (!c) { EHRefused(why, size, "no memory"); return NULL; }
    for (int i = 0; i < FileCount; i++) {
        char what[160];
        c->files[i] = EHJSONParse(files[i].bytes, files[i].length, 1, what, sizeof what);
        if (c->files[i]) continue;
        EHRefused(why, size, "%s: %s", FileNames[i], what);
        EHContentFree(c);
        return NULL;
    }
    if (numbers(c, why, size) && digests(c, files, why, size) && constraints(c->files[Constraints], why, size) &&
        preferences(c->files[Preferences], why, size) && classes(c, why, size) && defaults(c, why, size) &&
        inventory(c, why, size) && requirements(c, files[Requirements].length, why, size) && vocabulary(c, files[Vocabulary].length, why, size)) {
        static const int unread[] = {Aliases, Manifest, Runtime};
        for (int i = 0; i < 3; i++) {
            EHJSONFree(c->files[unread[i]]);
            c->files[unread[i]] = NULL;
        }
        return c;
    }
    EHContentFree(c);
    return NULL;
}

void EHContentFree(EHContent *content) {
    if (!content) return;
    for (int i = 0; i < FileCount; i++) EHJSONFree(content->files[i]);
    free(content->entries);
    free(content);
}

EHContent *EHContentOpen(const char *directory, char *why, size_t size) {
    if (why && size) why[0] = 0;
    DIR *d = opendir(directory);
    if (!d) { EHRefused(why, size, "%s: %s", directory, strerror(errno)); return NULL; }
    int known = 1;
    for (struct dirent *e; known && (e = readdir(d));) {
        known = !strcmp(e->d_name, ".") || !strcmp(e->d_name, "..");
        for (int i = 0; i < FileCount; i++) known |= !strcmp(e->d_name, FileNames[i]);
        if (!known) EHRefused(why, size, "the content has a file it does not know, %s", e->d_name);
    }
    closedir(d);
    Bytes files[FileCount] = {{NULL, 0}};
    char *read[FileCount] = {NULL};
    for (int i = 0; known && i < FileCount; i++) {
        char what[160], *path = malloc(strlen(directory) + strlen(FileNames[i]) + 2);
        if (!path) { known = EHRefused(why, size, "no memory"); break; }
        sprintf(path, "%s/%s", directory, FileNames[i]);
        files[i].bytes = read[i] = EHReadFile(path, EHJSONMaxBytes, &files[i].length, what, sizeof what);
        free(path);
        if (!read[i]) known = EHRefused(why, size, "%s: %s", FileNames[i], what);
    }
    EHContent *c = known ? make(files, why, size) : NULL;
    for (int i = 0; i < FileCount; i++) free(read[i]);
    return c;
}

static const EHContent *builtIn;

static void openBuiltIn(void) {
    Bytes files[FileCount];
    if (EHContentEmbeddedCount != FileCount) return;
    for (int i = 0; i < FileCount; i++) {
        if (strcmp(EHContentEmbedded[i].name, FileNames[i])) return;
        files[i] = (Bytes){EHContentEmbedded[i].bytes, EHContentEmbedded[i].length};
    }
    builtIn = make(files, NULL, 0);
}

const EHContent *EHContentBuiltIn(void) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, openBuiltIn);
    return builtIn;
}
