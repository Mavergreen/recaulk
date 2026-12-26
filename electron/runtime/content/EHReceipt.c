#define _DEFAULT_SOURCE         // realpath, under -std=c11 on Linux
#include "EHReceiptRules.h"
#include "EHShape.h"

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>

static const char ReceiptFile[] = "drydock-electron/receipt.json", HashFile[] = "drydock-electron/receipt.json.sha256";

struct EHReceipt {
    EHJSON *root;
    char digest[65];
};

// spec: grammar.md "Fuses" -- each fuse, and the first version that has it. Frozen for I = 1
static const struct { const char *name, *since; } Fuses[] = {{"run_as_node", "12.0.0"}, {"cookie_encryption", "13.1.0"},
    {"node_options", "15.0.0"}, {"node_cli_inspect", "15.0.0"}, {"embedded_asar_integrity_validation", "15.0.0"},
    {"only_load_app_from_asar", "15.0.0"}, {"load_browser_process_specific_v8_snapshot", "20.3.0"},
    {"grant_file_protocol_extra_privileges", "29.0.0"}, {"wasm_trap_handlers", "41.0.0"}};

int EHIsFuse(const char *name) {
    for (size_t f = 0; f < sizeof Fuses / sizeof *Fuses; f++) if (!strcmp(Fuses[f].name, name)) return 1;
    return 0;
}

// spec: grammar.md "Where a value came from"
static int provenance(const char *text, EHProvenance *from) {
    if (!text) return 0;
    if (!strcmp(text, "explicit")) return *from = EHExplicit, 1;
    if (!strcmp(text, "unresolved")) return *from = EHUnresolved, 1;
    if (!strcmp(text, "enforced")) return *from = EHEnforced, 1;
    return *from = EHDefault, !strncmp(text, "default(", 8);
}

EHRecorded EHRecordedValue(const EHJSON *record) {
    EHRecorded r = {NULL, EHUnresolved};
    if (!record || !provenance(EHTextAt(record, F(setting, "provenance")), &r.from)) return r;
    r.value = EHAt(record, F(setting, "value"));
    if (r.from == EHUnresolved && EHJSONTypeOf(r.value) == EHJSONIsNull) r.value = &EHJSONUnread;
    return r;
}

static const EHJSON *configurations(const EHReceipt *r) { return EHAt(r->root, F(receipt, "configurations")); }
static const EHJSON *electron(const EHReceipt *r) { return EHAt(EHAt(r->root, F(receipt, "input")), F(input, "electron")); }

const EHJSON *EHReceiptRoot(const EHReceipt *receipt) { return receipt->root; }
const char *EHReceiptDigest(const EHReceipt *receipt) { return receipt->digest; }
const char *EHReceiptVersion(const EHReceipt *r) { return EHTextAt(electron(r), F(electron, "version")); }
const char *EHReceiptNode(const EHReceipt *r) { return EHTextAt(electron(r), F(electron, "node")); }
const char *EHReceiptWebKit(const EHReceipt *r) { return EHTextAt(EHAt(r->root, F(receipt, "requirements")), F(requirements, "webkit")); }
int64_t EHReceiptContent(const EHReceipt *r) { return EHJSONInteger(EHAt(r->root, F(receipt, "content"))); }
int EHReceiptIsStrict(const EHReceipt *r) { return !strcmp(EHTextAt(r->root, F(receipt, "mode")), "strict"); }
EHRecorded EHReceiptApp(const EHReceipt *r, const char *name) { return EHRecordedValue(EHAt(EHAt(configurations(r), F(configurations, "app")), name)); }
const EHJSON *EHReceiptCreations(const EHReceipt *r) { return EHAt(configurations(r), F(configurations, "creations")); }
const char *EHCreationKind(const EHJSON *creation) { return EHTextAt(creation, F(creation, "kind")); }
const char *EHCreationPath(const EHJSON *creation) { return EHTextAt(EHAt(creation, F(page-creation, "source")), F(place, "path")); }
const EHJSON *EHCreationHandlers(const EHJSON *creation) { return EHAt(creation, F(page-creation, "handlers")); }
const EHJSON *EHCreationValues(const EHJSON *creation) { return EHAt(creation, F(page-creation, "values")); }

// spec: contentlib.check_fuses -- every fuse of the version once, with a state, and no other. I = 1 has no later fuse yet
int EHFusesAre(const EHJSON *items, const char *version, char *why, size_t size) {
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

// spec: receipt-schema.json, rules interface and content -- before the shape, because a receipt of another I or a later C
//       has names that this reader lacks
static int comesFirst(const EHJSON *root, const EHContent *content, char *why, size_t size) {
    const EHJSON *interface = EHAt(root, F(receipt, "interface")), *revision = EHAt(root, F(receipt, "content"));
    if (EHJSONTypeOf(interface) != EHJSONIsInteger || EHJSONInteger(interface) != EHInterface) {
        if (EHJSONInteger(interface) > EHInterface) return EHRefused(why, size, "interface: it is of a later interface than I = %d: a newer Recaulk is needed", EHInterface);
        return EHRefused(why, size, "interface: it is not of interface I = %d: a new conversion is needed", EHInterface);
    }
    if (EHJSONTypeOf(revision) != EHJSONIsInteger) return 1;
    long long own = EHJSONInteger(revision), here = EHContentNumber(content);
    if (own > here) return EHRefused(why, size, "content: it needs content C = %lld, and this runtime has C = %lld: a newer Recaulk is needed", own, here);
    const EHJSON *findings = EHAt(root, F(receipt, "findings"));
    if (EHJSONTypeOf(findings) != EHJSONIsArray) return 1;
    for (const EHJSON *f = EHJSONFirst(findings); f; f = EHJSONNext(f)) {
        const EHJSON *its = EHAt(f, F(id-finding, "content"));
        if (EHJSONTypeOf(its) == EHJSONIsInteger && EHJSONInteger(its) != own)
            return EHRefused(why, size, "content: a finding is of C = %lld, and the receipt of C = %lld", (long long)EHJSONInteger(its), own);
    }
    return 1;
}

EHReceipt *EHReceiptRead(const char *bytes, size_t length, const EHContent *content, char *why, size_t size) {
    char what[700];
    if (why && size) why[0] = 0;
    if (!content) { EHRefused(why, size, "the runtime has no content"); return NULL; }
    if (!length || length > (uint64_t)EHReceiptSchema.bytes) {
        EHRefused(why, size, "file: it has %zu bytes, not 1 to %lld", length, (long long)EHReceiptSchema.bytes);
        return NULL;
    }
    EHReceipt *r = calloc(1, sizeof *r);
    if (!r) { EHRefused(why, size, "no memory"); return NULL; }
    EHSHA256(bytes, length, r->digest);
    r->root = EHJSONParse(bytes, length, 1, what, sizeof what);
    if (!r->root) EHRefused(why, size, "file: %s", what);
    else if (!EHShapeFits(&EHReceiptSchema, r->root)) EHRefused(why, size, "file: it is nested too deep, or has too many values");
    else if (comesFirst(r->root, content, why, size)) {
        if (!EHShapeIs(&EHReceiptSchema, r->root, content, what, sizeof what)) EHRefused(why, size, "shape: %s", what);
        else if (EHReceiptObeys(r, content, why, size)) return r;
    }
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
    char hash[65], what[400];
    struct stat bundle;
    if (why && size) why[0] = 0;
    if (!bundleOf(resources, &bundle, what, sizeof what)) { EHRefused(why, size, "file: %s", what); return NULL; }
    size_t length = 0, hashLength = 0;
    char *bytes = inBundle(&bundle, resources, ReceiptFile, (size_t)EHReceiptSchema.bytes, &length, what, sizeof what);
    char *want = bytes ? inBundle(&bundle, resources, HashFile, 65, &hashLength, what, sizeof what) : NULL;
    EHReceipt *receipt = NULL;
    if (!want) EHRefused(why, size, "file: %s", what);
    else {
        EHSHA256(bytes, length, hash);
        if (hashLength != 65 || want[64] != '\n' || memcmp(want, hash, 64)) EHRefused(why, size, "file: %s is not the hash of %s", HashFile, ReceiptFile);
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
        EHRefused(why, size, "file: the executable: %s", strerror(errno));
        return NULL;
    }
    *strrchr(path, '/') = 0;        // a resolved path has one
    char *last = strrchr(path, '/');
    if (!last || strcasecmp(last, macos)) {
        EHRefused(why, size, "file: the executable is not in a bundle's Contents/MacOS");
        return NULL;
    }
    memcpy(last, beside, sizeof beside);
    return EHReceiptOpen(path, content, why, size);
}
