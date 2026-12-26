#define _DEFAULT_SOURCE         // realpath, under -std=c11 on Linux
#include "EHReceipt.h"

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>

// PROVISIONAL: Drydock may rename these, and Task 4B proposes the rest. A list of names is sorted, for EHKeys.
#define Interface "interface"
#define Content "content"
#define Input "input"
#define InputElectron "electron"
#define Configurations "configurations"
#define ConfigurationsApp "app"
#define ConfigurationsCreations "creations"
#define CreationKind "kind"
#define CreationValues "values"
#define RecordProvenance "provenance"
#define RecordValue "value"
static const char RootFields[] = Configurations " " Content " " Input " " Interface, InputFields[] = InputElectron,
                  ConfigurationsFields[] = ConfigurationsApp " " ConfigurationsCreations,
                  CreationFields[] = CreationKind " " CreationValues, RecordFields[] = RecordProvenance " " RecordValue;
static const char ReceiptFile[] = "drydock-electron/receipt.json", HashFile[] = "drydock-electron/receipt.json.sha256";

enum { MaxReceiptBytes = 16 << 20 };

struct EHReceipt {
    EHJSON *root;
    char digest[65];
};

// spec: grammar.md "The recorded set", rule 7 -- frozen for I = 1
static const char *const MustRecord[] = {"partition", "preload", "webviewTag", "sandbox", "contextIsolation", "webSecurity",
    "allowRunningInsecureContent", "nodeIntegration", "nodeIntegrationInSubFrames", "nodeIntegrationInWorker"};
// spec: grammar.md "Fuses" -- each fuse, and the first version that has it. Frozen for I = 1
static const struct { const char *name, *since; } Fuses[] = {{"run_as_node", "12.0.0"}, {"cookie_encryption", "13.1.0"},
    {"node_options", "15.0.0"}, {"node_cli_inspect", "15.0.0"}, {"embedded_asar_integrity_validation", "15.0.0"},
    {"only_load_app_from_asar", "15.0.0"}, {"load_browser_process_specific_v8_snapshot", "20.3.0"},
    {"grant_file_protocol_extra_privileges", "29.0.0"}, {"wasm_trap_handlers", "41.0.0"}};

int EHIsBundleId(const char *id) {
    size_t n = id ? strlen(id) : 0;
    if (!n || n > 255 || id[0] == '.' || id[n - 1] == '.' || strstr(id, "..")) return 0;
    return strspn(id, "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_-.") == n;
}

int EHIsFuse(const char *name) {
    for (size_t f = 0; f < sizeof Fuses / sizeof *Fuses; f++) if (!strcmp(Fuses[f].name, name)) return 1;
    return 0;
}

// "expected these fields" by name: what is missing, or what it does not know.
static int fields(const EHJSON *object, const char *names, const char *what, char *why, size_t size) {
    if (EHKeys(object, names)) return 1;
    if (EHJSONTypeOf(object) != EHJSONIsObject) return EHRefused(why, size, "%s is not an object", what);
    for (const char *at = names; *at;) {
        char name[64];
        size_t n = strcspn(at, " ");
        snprintf(name, sizeof name, "%.*s", (int)n, at);
        if (!EHJSONMember(object, name)) return EHRefused(why, size, "%s has no field %s", what, name);
        at += n + (at[n] == ' ');
    }
    for (const EHJSON *m = EHJSONFirst(object); m; m = EHJSONNext(m)) {
        const char *at = names, *key = EHJSONKey(m);
        size_t n = strcspn(at, " ");
        while (*at && (strlen(key) != n || strncmp(at, key, n))) { at += n + (at[n] == ' '); n = strcspn(at, " "); }
        if (!*at) return EHRefused(why, size, "%s has a field it does not know, %.64s", what, key);
    }
    return EHRefused(why, size, "%s has other fields than %s", what, names);
}

// spec: grammar.md "Where a value came from" -- VERSION gets what a default is for
static int provenance(const char *text, EHProvenance *from, char version[64]) {
    if (!text) return 0;
    if (!strcmp(text, "explicit")) return *from = EHExplicit, 1;
    if (!strcmp(text, "unresolved")) return *from = EHUnresolved, 1;
    if (!strcmp(text, "enforced")) return *from = EHEnforced, 1;
    size_t n = strlen(text);
    if (strncmp(text, "default(", 8) || n < 9 || n - 9 >= 64 || text[n - 1] != ')') return 0;
    memcpy(version, text + 8, n - 9);
    version[n - 9] = 0;
    return *from = EHDefault, EHIsVersion(version);
}

EHRecorded EHRecordedValue(const EHJSON *record) {
    EHRecorded r = {NULL, EHUnresolved};
    char version[64];
    if (!record || !provenance(EHJSONString(EHJSONMember(record, RecordProvenance)), &r.from, version)) return r;
    r.value = EHJSONMember(record, RecordValue);
    if (r.from == EHUnresolved && EHJSONTypeOf(r.value) == EHJSONIsNull) r.value = &EHJSONUnread;
    return r;
}

static const EHJSON *configurations(const EHReceipt *r, const char *name) {
    return EHJSONMember(EHJSONMember(r->root, Configurations), name);
}

const EHJSON *EHReceiptRoot(const EHReceipt *receipt) { return receipt->root; }
const char *EHReceiptDigest(const EHReceipt *receipt) { return receipt->digest; }
const char *EHReceiptVersion(const EHReceipt *r) { return EHJSONString(EHJSONMember(EHJSONMember(r->root, Input), InputElectron)); }
EHRecorded EHReceiptApp(const EHReceipt *r, const char *name) { return EHRecordedValue(EHJSONMember(configurations(r, ConfigurationsApp), name)); }
const EHJSON *EHReceiptCreations(const EHReceipt *r) { return configurations(r, ConfigurationsCreations); }
const char *EHCreationKind(const EHJSON *creation) { return EHJSONString(EHJSONMember(creation, CreationKind)); }
const EHJSON *EHCreationValues(const EHJSON *creation) { return EHJSONMember(creation, CreationValues); }

// spec: contentlib.check_fuses -- every fuse of the version once, with a state, and no other. I = 1 has no later fuse yet
static int fuses(const EHJSON *items, const char *version, char *why, size_t size) {
    unsigned seen = 0;
    enum { Count = sizeof Fuses / sizeof *Fuses };
    for (const EHJSON *i = EHJSONFirst(items); i; i = EHJSONNext(i)) {
        const char *item = EHJSONString(i), *state = strchr(item, '=');
        size_t f = 0, n = state ? (size_t)(state - item) : 0;
        while (f < Count && (strlen(Fuses[f].name) != n || strncmp(Fuses[f].name, item, n))) f++;
        if (f == Count || (strcmp(state, "=on") && strcmp(state, "=off") && strcmp(state, "=removed")))
            return EHRefused(why, size, "%.64s is not a fuse and its state", item);
        if (EHVersionOrder(Fuses[f].since, version) > 0) return EHRefused(why, size, "Electron %s has no fuse %s", version, Fuses[f].name);
        if (seen & 1u << f) return EHRefused(why, size, "the fuse %s has two states", Fuses[f].name);
        seen |= 1u << f;
    }
    for (size_t f = 0; f < Count; f++)
        if (!(seen & 1u << f) && EHVersionOrder(Fuses[f].since, version) <= 0)
            return EHRefused(why, size, "the fuse %s is not recorded", Fuses[f].name);
    return 1;
}

static int appRecord(const char *name, const char *type, const EHJSON *record, const char *version, char *why, size_t size) {
    if (!fields(record, RecordFields, name, why, size)) return 0;
    EHRecorded r = EHRecordedValue(record);
    int list = !strcmp(type, "strings"), isFuses = !strcmp(name, "fuses"), isSwitches = !strcmp(name, "switches");
    if (!r.value || r.from == EHDefault || (r.from == EHEnforced && !isSwitches))
        return EHRefused(why, size, "%s has a provenance it cannot have", name);
    if (r.value == &EHJSONUnread) return !isFuses || EHRefused(why, size, "fuses are unresolved");
    if (!list) {
        if (EHJSONTypeOf(r.value) != EHJSONIsBoolean || r.from != EHExplicit) return EHRefused(why, size, "%s is not a boolean", name);
        return 1;
    }
    if (!EHIsSet(r.value)) return EHRefused(why, size, "%s is not a sorted set of strings", name);
    if (isFuses) return r.from == EHExplicit ? fuses(r.value, version, why, size) : EHRefused(why, size, "fuses are unresolved");
    if (!strcmp(name, "scheme_privileges"))
        for (const EHJSON *i = EHJSONFirst(r.value); i; i = EHJSONNext(i))
            if (!EHIsPrivileges(EHJSONString(i))) return EHRefused(why, size, "%.64s is not a scheme's privileges", EHJSONString(i));
    return 1;
}

// spec: contentlib.check_json_set -- several known values: at least two, in the order of their JSON text
static int isValueSet(const EHJSON *list) {
    char *before = NULL;
    int ok = EHJSONCount(list) >= 2;
    for (const EHJSON *i = EHJSONFirst(list); ok && i; i = EHJSONNext(i)) {
        char *text = EHJSONTypeOf(i) == EHJSONIsArray || EHJSONTypeOf(i) == EHJSONIsObject ? NULL : EHJSONText(i);
        ok = text && (!before || strcmp(before, text) < 0);
        free(before);
        before = text;
    }
    free(before);
    return ok;
}

static int creation(const EHJSON *c, const EHContent *content, const EHJSON *row, const char *version, char *why, size_t size) {
    if (!fields(c, CreationFields, "a recorded creation", why, size)) return 0;
    const char *kind = EHCreationKind(c);
    if (!kind || !EHHas(EHJSONMember(EHContentFile(content, "constraints.json"), "creations"), kind))
        return EHRefused(why, size, "%.64s is not a kind of creation", kind ? kind : "something");
    const EHJSON *values = EHCreationValues(c);
    if (EHJSONTypeOf(values) != EHJSONIsObject) return EHRefused(why, size, "a recorded creation's values are not an object");
    for (const EHJSON *m = EHJSONFirst(values); m; m = EHJSONNext(m)) {
        const char *name = EHJSONKey(m), *class = EHContentPreferenceClass(content, name);
        if (!class || !strcmp(name, "session")) return EHRefused(why, size, "a recorded creation has %.64s", name);
        if (!fields(m, RecordFields, name, why, size)) return 0;
        char of[64];
        EHRecorded r = EHRecordedValue(m);
        if (!r.value || r.from == EHEnforced) return EHRefused(why, size, "%s has a provenance it cannot have", name);
        if (r.from == EHUnresolved && r.value != &EHJSONUnread) return EHRefused(why, size, "%s is unresolved, and has a value", name);
        if (r.from == EHDefault && (!provenance(EHJSONString(EHJSONMember(m, RecordProvenance)), &r.from, of) || strcmp(of, version)))
            return EHRefused(why, size, "%s is the default of another version", name);
        int inert = !strcmp(class, "inert"), several = EHJSONTypeOf(r.value) == EHJSONIsArray;
        if (!inert && (EHJSONTypeOf(r.value) == EHJSONIsObject || (several && (r.from != EHExplicit || !isValueSet(r.value)))))
            return EHRefused(why, size, "%s's values are not a set in the order of their JSON text", name);
    }
    for (size_t i = 0; i < sizeof MustRecord / sizeof *MustRecord; i++) {
        const char *class = EHContentPreferenceClass(content, MustRecord[i]);
        if (class && strcmp(class, "inert") && EHNamed(EHJSONMember(row, "preferences"), MustRecord[i]) && !EHJSONMember(values, MustRecord[i]))
            return EHRefused(why, size, "a recorded creation lacks %s", MustRecord[i]);
    }
    return 1;
}

static int check(const EHReceipt *r, const EHContent *content, char *why, size_t size) {
    const EHJSON *interface = EHJSONMember(r->root, Interface), *revision = EHJSONMember(r->root, Content);
    // the interface first: a receipt of another one has other fields
    if (EHJSONTypeOf(r->root) == EHJSONIsObject && interface && (EHJSONTypeOf(interface) != EHJSONIsInteger || EHJSONInteger(interface) != EHInterface))
        return EHRefused(why, size, "the receipt is not of interface I = %d", EHInterface);
    if (!fields(r->root, RootFields, "the receipt", why, size) || !fields(EHJSONMember(r->root, Input), InputFields, Input, why, size) ||
        !fields(EHJSONMember(r->root, Configurations), ConfigurationsFields, Configurations, why, size)) return 0;
    if (EHJSONTypeOf(revision) != EHJSONIsInteger || EHJSONInteger(revision) < 0) return EHRefused(why, size, "the receipt's content is not a number");
    if (EHJSONInteger(revision) > EHContentNumber(content))
        return EHRefused(why, size, "the receipt needs content C = %lld, and this runtime has C = %lld", (long long)EHJSONInteger(revision),
                         (long long)EHContentNumber(content));
    const char *version = EHReceiptVersion(r);
    const EHJSON *row = EHContentRow(content, version);
    if (!row) return EHRefused(why, size, "the defaults table does not cover Electron %.64s", version ? version : "without a version");
    const EHJSON *app = configurations(r, ConfigurationsApp), *types = EHJSONMember(EHContentFile(content, "constraints.json"), "app");
    if (EHJSONTypeOf(app) != EHJSONIsObject) return EHRefused(why, size, "the app-wide records are not an object");
    for (const EHJSON *m = EHJSONFirst(app); m; m = EHJSONNext(m))
        if (!EHJSONMember(types, EHJSONKey(m))) return EHRefused(why, size, "there is no app-wide record %.64s", EHJSONKey(m));
    for (const EHJSON *t = EHJSONFirst(types); t; t = EHJSONNext(t)) {
        const EHJSON *record = EHJSONMember(app, EHJSONKey(t));
        if (!record) return EHRefused(why, size, "the app-wide record %s is missing", EHJSONKey(t));
        if (!appRecord(EHJSONKey(t), EHJSONString(t), record, version, why, size)) return 0;
    }
    const EHJSON *creations = EHReceiptCreations(r);
    if (EHJSONTypeOf(creations) != EHJSONIsArray) return EHRefused(why, size, "the recorded creations are not a list");
    for (const EHJSON *c = EHJSONFirst(creations); c; c = EHJSONNext(c)) if (!creation(c, content, row, version, why, size)) return 0;
    return 1;
}

EHReceipt *EHReceiptRead(const char *bytes, size_t length, const EHContent *content, char *why, size_t size) {
    if (why && size) why[0] = 0;
    if (!content) { EHRefused(why, size, "the runtime has no content"); return NULL; }
    EHReceipt *r = calloc(1, sizeof *r);
    if (!r) { EHRefused(why, size, "no memory"); return NULL; }
    EHSHA256(bytes, length, r->digest);
    r->root = EHJSONParse(bytes, length, 1, why, size);
    if (r->root && check(r, content, why, size)) return r;
    EHReceiptFree(r);
    return NULL;
}

void EHReceiptFree(EHReceipt *receipt) {
    if (!receipt) return;
    EHJSONFree(receipt->root);
    free(receipt);
}

// Whether a real path is of something in the directory. By identity and not by name: a disk may take any letter case.
static int isIn(const struct stat *directory, const char *path) {
    char at[PATH_MAX];
    struct stat s;
    snprintf(at, sizeof at, "%s", path);
    for (char *slash; (slash = strrchr(at, '/')) && slash != at;) {
        *slash = 0;
        if (!stat(at, &s) && s.st_dev == directory->st_dev && s.st_ino == directory->st_ino) return 1;
    }
    return 0;
}

// A file's text, once its real path is known to be in the bundle.
static char *inBundle(const struct stat *bundle, const char *resources, const char *name, size_t limit, size_t *length, char *why, size_t size) {
    char path[PATH_MAX], real[PATH_MAX], what[160];
    int n = snprintf(path, sizeof path, "%s/%s", resources, name);
    if (n < 0 || (size_t)n >= sizeof path || !realpath(path, real)) {
        EHRefused(why, size, "%s: %s", name, n >= 0 && (size_t)n < sizeof path ? strerror(errno) : "its path is too long");
        return NULL;
    }
    if (!isIn(bundle, real)) { EHRefused(why, size, "%s is reached through a link to a file outside the bundle", name); return NULL; }
    char *bytes = EHReadFile(real, limit, length, what, sizeof what);
    if (!bytes) EHRefused(why, size, "%s: %s", name, what);
    return bytes;
}

// The bundle that RESOURCES names, before any link in it is followed: "Contents/Resources" is taken off the text.
static int bundleOf(const char *resources, struct stat *bundle, char *why, size_t size) {
    static const char tail[] = "/Contents/Resources";
    char app[PATH_MAX], real[PATH_MAX];
    size_t n = strlen(resources), t = sizeof tail - 1;
    if (n <= t || n >= sizeof app || strcasecmp(resources + n - t, tail)) return EHRefused(why, size, "it is not a bundle's Contents/Resources");
    memcpy(app, resources, n - t);
    app[n - t] = 0;
    if (!realpath(app, real) || stat(real, bundle)) return EHRefused(why, size, "the bundle: %s", strerror(errno));
    return strcmp(real, "/") ? 1 : EHRefused(why, size, "it is not a bundle's Contents/Resources");
}

EHReceipt *EHReceiptOpen(const char *resources, const EHContent *content, char *why, size_t size) {
    char hash[65];
    struct stat bundle;
    if (why && size) why[0] = 0;
    if (!bundleOf(resources, &bundle, why, size)) return NULL;
    size_t length = 0, hashLength = 0;
    char *bytes = inBundle(&bundle, resources, ReceiptFile, MaxReceiptBytes, &length, why, size);
    char *want = bytes ? inBundle(&bundle, resources, HashFile, 65, &hashLength, why, size) : NULL;
    EHReceipt *receipt = NULL;
    if (want) {
        EHSHA256(bytes, length, hash);
        if (hashLength != 65 || want[64] != '\n' || memcmp(want, hash, 64)) EHRefused(why, size, "%s is not the hash of %s", HashFile, ReceiptFile);
        else receipt = EHReceiptRead(bytes, length, content, why, size);
    }
    free(want);
    free(bytes);
    return receipt;
}

EHReceipt *EHReceiptOpenFor(const char *executable, const EHContent *content, char *why, size_t size) {
    static const char macos[] = "/MacOS", beside[] = "/Resources";
    char path[PATH_MAX + sizeof beside];
    if (why && size) why[0] = 0;
    if (!realpath(executable, path)) {
        EHRefused(why, size, "the executable: %s", strerror(errno));
        return NULL;
    }
    *strrchr(path, '/') = 0;        // a resolved path has one
    char *last = strrchr(path, '/');
    if (!last || strcasecmp(last, macos)) {
        EHRefused(why, size, "the executable is not in a bundle's Contents/MacOS");
        return NULL;
    }
    memcpy(last, beside, sizeof beside);
    return EHReceiptOpen(path, content, why, size);
}
