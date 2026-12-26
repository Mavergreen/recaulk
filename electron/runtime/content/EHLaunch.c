#include "EHLaunch.h"
#include "EHReceiptRules.h"

#include <stdlib.h>
#include <string.h>

static const EHJSON *environment(const EHReceipt *receipt) { return EHAt(EHReceiptRoot(receipt), F(receipt, "environment")); }

static int sameMajor(const char *a, const char *b) {
    size_t n = strcspn(a, ".");
    return n == strcspn(b, ".") && !strncmp(a, b, n);
}

// Whether REAL is RECORDED, or goes on from it with a full stop.
static int goesOn(const char *real, const char *recorded) {
    size_t n = strlen(recorded);
    return !strncmp(real, recorded, n) && (!real[n] || real[n] == '.');
}

int EHLaunchPresented(const EHContent *content, const EHReceipt *receipt, const EHMeasured *real, char *why, size_t size) {
    const EHJSON *said = environment(receipt);
    const char *electron = EHTextAt(said, F(environment, "process.versions.electron")), *chrome = EHTextAt(said, F(environment, "process.versions.chrome"));
    int served = 0;
    if (why && size) why[0] = 0;
    for (const EHJSON *p = EHJSONFirst(EHAt(EHContentRequirements(content), F(requirements, "presentations"))); p; p = EHJSONNext(p)) {
        const char *its = EHTextAt(p, F(presentation, "chrome"));
        served |= EHInRanges(EHAt(p, F(presentation, "electron")), electron) && (!its || !strcmp(its, chrome));
    }
    if (!served) return EHRefused(why, size, "presented: this runtime doesn't present Electron %s with Chrome %s", electron, chrome);
    const struct { const char *name, *real; } each[] = {{F(environment, "os.release"), real->osRelease},
        {F(environment, "process.getSystemVersion"), real->systemVersion}, {F(environment, "process.versions.node"), real->node}};
    for (int i = 0; i < 3; i++) {
        const char *recorded = EHTextAt(said, each[i].name);
        if (!each[i].real) return EHRefused(why, size, "presented: the runtime couldn't read its own %s", each[i].name);
        if (i == 2 && !sameMajor(each[i].real, recorded)) continue;     // EHLaunchNode's
        if (!goesOn(each[i].real, recorded))
            return EHRefused(why, size, "presented: %s is %.64s, and the app was converted for %s", each[i].name, each[i].real, recorded);
    }
    return 1;
}

int EHLaunchNode(const EHReceipt *receipt, const char *node, int *differs, char *why, size_t size) {
    size_t n = node ? strspn(node, "0123456789") : 0;
    *differs = 0;
    if (why && size) why[0] = 0;
    if (!n || node[n] != '.') return EHRefused(why, size, "node: the runtime couldn't read its own Node's version");
    const char *original = EHReceiptNode(receipt), *recorded = EHTextAt(environment(receipt), F(environment, "process.versions.node"));
    *differs = !sameMajor(node, original) || !sameMajor(node, recorded);
    return !*differs || !EHReceiptIsStrict(receipt) ||
           EHRefused(why, size, "node: this runtime has Node %.64s; the app was made for %s, and converted for %s", node, original, recorded);
}

// spec: contentlib.product_key -- X.Y.Z-mavericks.N, whose order is SemVer's
static int isRelease(const char *version) {
    const char *dash = version ? strchr(version, '-') : NULL;
    return dash && EHIsVersion(version) && !strncmp(dash, "-mavericks.", 11) && strspn(dash + 11, "0123456789") == strlen(dash + 11);
}

int EHLaunchAddons(const EHReceipt *receipt, int64_t napi, int64_t modules, const char *product, const char *version, char *why, size_t size) {
    if (why && size) why[0] = 0;
    const EHJSON *addons = EHAt(EHAt(EHReceiptRoot(receipt), F(receipt, "requirements")), F(requirements, "node"));
    for (const EHJSON *a = EHJSONFirst(addons); a; a = EHJSONNext(a)) {
        const char *path = EHTextAt(a, F(napi-addon, "path"));
        const EHJSON *needsNapi = EHAt(a, F(napi-addon, "napi")), *needs = EHAt(a, F(node-addon, "modules")), *cxx = EHAt(a, F(napi-addon, "cxx_runtime"));
        if (needsNapi && napi < EHJSONInteger(needsNapi))
            return EHRefused(why, size, "addons: %.300s needs N-API %lld, and this Node has %lld", path, (long long)EHJSONInteger(needsNapi), (long long)napi);
        if (!needsNapi && modules != EHJSONInteger(needs))
            return EHRefused(why, size, "addons: %.300s needs a Node of module version %lld, and this one's is %lld", path, (long long)EHJSONInteger(needs), (long long)modules);
        if (!cxx) continue;
        const char *its = EHTextAt(cxx, F(cxx-product, "product")), *least = EHTextAt(cxx, F(cxx-product, "min_version"));
        if (!product || strcmp(its, product) || (least && (!isRelease(version) || EHVersionOrder(version, least) < 0)))
            return EHRefused(why, size, "addons: %.300s needs the C++ runtime %s%s%s, and this runtime has %.64s %.64s", path, its, least ? " " : "",
                             least ? least : "", product ? product : "none that it can read", version ? version : "");
    }
    return 1;
}

static int byId(const void *a, const void *b) {
    return strcmp(EHTextAt(*(const EHJSON *const *)a, F(id-finding, "id")), EHTextAt(*(const EHJSON *const *)b, F(id-finding, "id")));
}

// spec: contentlib.got_worse
static int rank(const char *status) {
    static const char *const order[] = {"full", "partial", "unverified", "unavailable"};
    int i = 0;
    while (status && i < 4 && strcmp(order[i], status)) i++;
    return status ? i : 4;
}

int EHLaunchStatuses(const EHContent *content, const EHReceipt *receipt, EHJSON **worse, char *why, size_t size) {
    const EHJSON *findings = EHAt(EHReceiptRoot(receipt), F(receipt, "findings"));
    const EHJSON **all = calloc(EHJSONCount(findings) + 1, sizeof *all);
    size_t count = 0, found = 0;
    const char *said = NULL, *first = "", *was = "", *is = NULL;
    EHText t = {0};
    *worse = NULL;
    if (why && size) why[0] = 0;
    if (!all) return EHRefused(why, size, "statuses: no memory");
    // one with candidates has no status, because no one entry was relied on
    for (const EHJSON *f = EHJSONFirst(findings); f; f = EHJSONNext(f)) if (EHAt(f, F(id-finding, "id"))) all[count++] = f;
    qsort(all, count, sizeof *all, byId);
    EHTextAdd(&t, "[");
    for (size_t i = 0; i < count; i++) {
        const char *id = EHTextAt(all[i], F(id-finding, "id")), *before = EHTextAt(all[i], F(id-finding, "status"));
        const char *now = EHContentStatus(content, id, EHReceiptVersion(receipt));
        if (rank(now) <= rank(before) || (said && !strcmp(said, id))) continue;
        if (!found++) { first = id; was = before; is = now; }
        said = id;
        EHTextAdd(&t, found > 1 ? ",{\"before\":" : "{\"before\":");
        EHTextString(&t, before);
        EHTextAdd(&t, ",\"entry\":");
        EHTextString(&t, id);
        EHTextAdd(&t, ",\"now\":");
        if (now) EHTextString(&t, now);
        else EHTextAdd(&t, "null");
        EHTextAdd(&t, "}");
    }
    EHTextAdd(&t, "]");
    if (!t.failed) *worse = EHJSONParse(t.text, t.length, 1, NULL, 0);
    free(t.text);
    free(all);
    if (!*worse) return EHRefused(why, size, "statuses: no memory");
    return !found || !EHReceiptIsStrict(receipt) ||
           EHRefused(why, size, "statuses: %s was %s when the app was converted, and is %s now, as are %zu others: a new conversion is needed", first, was,
                     is ? is : "not there", found - 1);
}
