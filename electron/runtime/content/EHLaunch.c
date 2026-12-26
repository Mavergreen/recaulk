#include "EHLaunch.h"
#include "EHReceiptRules.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const EHJSON *environment(const EHReceipt *receipt) { return EHAt(EHReceiptRoot(receipt), F(receipt, "environment")); }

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
        if (i == 2 && !EHSameMajor(each[i].real, recorded)) continue;     // EHLaunchNode's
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
    *differs = !EHSameMajor(node, original) || !EHSameMajor(node, recorded);
    return !*differs || !EHReceiptIsStrict(receipt) ||
           EHRefused(why, size, "node: this runtime has Node %.64s; the app was made for %s, and converted for %s", node, original, recorded);
}

// spec: contentlib.product_key -- X.Y.Z-mavericks.N, whose order is SemVer's
static int isRelease(const char *version) {
    const char *dash = version ? strchr(version, '-') : NULL;
    return dash && EHIsVersion(version) && !strncmp(dash, "-mavericks.", 11) && strspn(dash + 11, "0123456789") == strlen(dash + 11);
}

// What ADDON needs that a Node with these numbers doesn't have
static int areItsNumbersMet(const EHJSON *addon, int64_t napi, int64_t modules, char *why, size_t size) {
    const char *path = EHTextAt(addon, F(napi-addon, "path"));
    const EHJSON *needsNapi = EHAt(addon, F(napi-addon, "napi")), *needs = EHAt(addon, F(node-addon, "modules"));
    if (needsNapi && napi < EHJSONInteger(needsNapi))
        return EHRefused(why, size, "%.300s needs N-API %lld, and this Node has %lld", path, (long long)EHJSONInteger(needsNapi), (long long)napi);
    if (!needsNapi && modules != EHJSONInteger(needs))
        return EHRefused(why, size, "%.300s needs a Node of module version %lld, and this one's is %lld", path, (long long)EHJSONInteger(needs), (long long)modules);
    return 1;
}

// What ADDON needs that PRODUCT isn't. Its version is not looked at
static int isItsProductMet(const EHJSON *addon, const char *product, char *why, size_t size) {
    const char *path = EHTextAt(addon, F(napi-addon, "path")), *its = EHTextAt(EHAt(addon, F(napi-addon, "cxx_runtime")), F(cxx-product, "product"));
    return !its || (product && !strcmp(its, product)) ||
           EHRefused(why, size, "%.300s needs the C++ runtime %s, and this Node is on %.64s", path, its, product ? product : "none that can be read");
}

static const EHJSON *addonsOf(const EHReceipt *receipt) {
    return EHAt(EHAt(EHReceiptRoot(receipt), F(receipt, "requirements")), F(requirements, "node"));
}

// spec: observation-schema.json, requirement-refused -- its words for a Node, from what is furthest from running an app to what is
// nearest to it. Each says that nothing before it is lacking
typedef enum { LacksNode, LacksNumbers, LacksLibrary, LacksNothing } Lack;
static const char *const Words[] = {"node", "addon", "cxx-runtime", NULL};

// What a Node with these numbers, on PRODUCT, lacks for the addons. VERSION is of PRODUCT, and looked at only if VERSIONS
static Lack lackOfAddons(const EHReceipt *receipt, int64_t napi, int64_t modules, const char *product, const char *version, int versions, char *why, size_t size) {
    // the numbers of every addon first, because the word is of all of them
    for (const EHJSON *a = EHJSONFirst(addonsOf(receipt)); a; a = EHJSONNext(a)) if (!areItsNumbersMet(a, napi, modules, why, size)) return LacksNumbers;
    for (const EHJSON *a = EHJSONFirst(addonsOf(receipt)); a; a = EHJSONNext(a)) {
        if (!isItsProductMet(a, product, why, size)) return LacksLibrary;
        const char *least = EHTextAt(EHAt(a, F(napi-addon, "cxx_runtime")), F(cxx-product, "min_version"));
        if (versions && least && (!isRelease(version) || EHVersionOrder(version, least) < 0)) {
            EHRefused(why, size, "%.300s needs the C++ runtime %s %s, and this runtime has %.64s", EHTextAt(a, F(napi-addon, "path")), product, least,
                      version ? version : "none that it can read");
            return LacksLibrary;
        }
    }
    return LacksNothing;
}

int EHLaunchAddons(const EHReceipt *receipt, int64_t napi, int64_t modules, const char *product, const char *version, const char **requirement,
                   char *why, size_t size) {
    char what[600];
    if (why && size) why[0] = 0;
    Lack lack = lackOfAddons(receipt, napi, modules, product, version, 1, what, sizeof what);
    *requirement = Words[lack];
    return lack == LacksNothing || EHRefused(why, size, "addons: %s", what);
}

// platform: every key that share/node/embedding.json of nodejs-24.24.0-mavericks.15 has, and what each is
typedef enum { Whole, Text, Texts, Runtime } Fact;
static const struct { const char *name; Fact is; } Facts[] = {{"module_version", Whole}, {"napi_version", Whole}, {"release", Text},
    {"node_version", Text}, {"arch", Text}, {"min_macos", Text}, {"dylib", Text}, {"install_name", Text}, {"startup_snapshot", Text},
    {"headers", Text}, {"defines", Texts}, {"cxxflags", Texts}, {"cxx_runtime", Runtime}};

static const char *fact(const EHJSON *embedding, const char *name) { return EHJSONString(EHJSONMember(embedding, name)); }
static int isText(const EHJSON *v) { return EHJSONString(v) && *EHJSONString(v); }

static int isFact(const EHJSON *v, Fact is) {
    if (is == Whole) return EHJSONInteger(v) > 0;
    if (is == Text) return isText(v);
    if (is == Runtime) return isText(EHJSONMember(v, "product")) && isText(EHJSONMember(v, "min_version"));
    for (const EHJSON *i = EHJSONFirst(v); i; i = EHJSONNext(i)) if (!isText(i)) return 0;
    return EHJSONTypeOf(v) == EHJSONIsArray;
}

// spec: receiptlib.check_installed -- ITEM is of the content's node, and E the value of embedding.json. LACK gets LacksLibrary if
// the Node itself will do, and what its load commands lead to won't
static int isInstalled(const EHJSON *item, const EHJSON *e, const EHInstalled *node, Lack *lack, char *why, size_t size) {
    const char *floor = EHTextAt(item, F(node, "floor")), *wants = EHTextAt(EHAt(item, F(node, "cxx_runtime")), F(cxx-runtime, "product"));
    int64_t modules = EHJSONInteger(EHAt(item, F(node, "modules"))), napi = EHJSONInteger(EHAt(item, F(node, "napi")));
    // the schema comes first, because another one's keys may be others, or mean something else
    if (EHJSONInteger(EHJSONMember(e, "schema")) != 1) return EHRefused(why, size, "its embedding.json is not of schema 1, which this runtime reads");
    for (size_t i = 0; i < sizeof Facts / sizeof *Facts; i++)
        if (!isFact(EHJSONMember(e, Facts[i].name), Facts[i].is)) return EHRefused(why, size, "its embedding.json has no %s that can be read", Facts[i].name);
    const char *release = fact(e, "release"), *version = fact(e, "node_version");
    const char *product = fact(EHJSONMember(e, "cxx_runtime"), "product"), *least = fact(EHJSONMember(e, "cxx_runtime"), "min_version");
    int64_t itsModules = EHJSONInteger(EHJSONMember(e, "module_version")), itsNapi = EHJSONInteger(EHJSONMember(e, "napi_version"));
    size_t n = strlen(version);
    if (!isRelease(release) || strncmp(release, version, n) || release[n] != '-')
        return EHRefused(why, size, "its release %.64s is not one of Node %.64s", release, version);
    if (!EHSameMajor(release, floor) || EHVersionOrder(release, floor) < 0) return EHRefused(why, size, "it is %.64s", release);
    if (strcmp(fact(e, "arch"), "x86_64")) return EHRefused(why, size, "it is for %.64s", fact(e, "arch"));
    if (itsModules != modules || itsNapi < napi)
        return EHRefused(why, size, "it has module version %lld and N-API %lld, not %lld and %lld", (long long)itsModules, (long long)itsNapi,
                         (long long)modules, (long long)napi);
    if (strcmp(product, wants)) return EHRefused(why, size, "it is on the C++ runtime %.64s, not %s", product, wants);
    if (!isRelease(least)) return EHRefused(why, size, "its min_version %.64s is no release", least);
    int isOn = node->product && !strcmp(node->product, product) && isRelease(node->version) && EHVersionOrder(node->version, least) >= 0;
    *lack = isOn ? LacksNothing : LacksLibrary;
    return isOn ||
           EHRefused(why, size, "it needs %.64s %.64s or later, and what it would load is %.64s %.64s", product, least,
                     node->product ? node->product : "none that can be read", node->version ? node->version : "");
}

// EMBEDDING gets the value of embedding.json, for EHJSONFree, unless the Node itself is lacking.
static Lack lackOf(const EHJSON *item, const EHInstalled *node, EHJSON **embedding, char *why, size_t size) {
    Lack lack = LacksNode;
    char what[400] = "";
    const char *floor = EHTextAt(item, F(node, "floor"));
    int major = (int)strcspn(floor, ".");
    *embedding = node && node->embedding ? EHJSONParse(node->embedding, node->length, 0, what, sizeof what) : NULL;
    if (*embedding && isInstalled(item, *embedding, node, &lack, what, sizeof what)) return LacksNothing;
    if (lack == LacksNode) {
        EHJSONFree(*embedding);
        *embedding = NULL;
    }
    if (!node) snprintf(what, sizeof what, "there is none");
    else if (!node->embedding) snprintf(what, sizeof what, "it has no embedding.json, so it is too old");
    EHRefused(why, size, "node%.*s %s or later is needed: %s", major, floor, floor, what);
    return lack;
}

static const EHInstalled *ofMajor(const char *floor, const EHInstalled *installed, size_t count) {
    for (size_t i = 0; i < count; i++) {
        char major[32];
        snprintf(major, sizeof major, "%lld", (long long)installed[i].major);
        if (EHSameMajor(major, floor)) return &installed[i];
    }
    return NULL;
}

static const EHJSON *itemsOf(const EHContent *content) { return EHAt(EHContentRequirements(content), F(requirements, "node")); }

int EHLaunchInstalled(const EHContent *content, const EHInstalled *node, char *why, size_t size) {
    char what[600];
    if (why && size) why[0] = 0;
    for (const EHJSON *i = EHJSONFirst(itemsOf(content)); i; i = EHJSONNext(i)) {
        EHJSON *embedding;
        if (!ofMajor(EHTextAt(i, F(node, "floor")), node, 1)) continue;
        int ok = lackOf(i, node, &embedding, what, sizeof what) == LacksNothing;
        EHJSONFree(embedding);
        return ok || EHRefused(why, size, "installed: %s", what);
    }
    return EHRefused(why, size, "installed: this runtime takes no Node %lld", (long long)node->major);
}

// spec: receiptlib.choose_node
int EHLaunchChosen(const EHContent *content, const EHReceipt *receipt, const EHInstalled *installed, size_t count, const EHInstalled **chosen,
                   const char **requirement, char *why, size_t size) {
    const char *recorded = EHTextAt(environment(receipt), F(environment, "process.versions.node")), *highest = NULL;
    const EHInstalled *best = NULL, *own = NULL;
    int listed = 0;
    Lack nearest = LacksNode;
    EHText t = {0};
    if (why && size) why[0] = 0;
    *chosen = NULL;
    *requirement = Words[LacksNode];
    for (const EHJSON *i = EHJSONFirst(itemsOf(content)); i; i = EHJSONNext(i)) {
        const char *floor = EHTextAt(i, F(node, "floor"));
        const EHInstalled *node = ofMajor(floor, installed, count);
        EHJSON *embedding;
        char what[600], its[600];
        int isOwn = EHSameMajor(recorded, floor), forAddon = 0;
        Lack lack = lackOf(i, node, &embedding, what, sizeof what);
        listed |= isOwn;
        if (lack != LacksNode) {
            // an addon that needs other numbers comes before the Node's own library, by the order of the words
            Lack addons = lackOfAddons(receipt, EHJSONInteger(EHJSONMember(embedding, "napi_version")), EHJSONInteger(EHJSONMember(embedding, "module_version")),
                                       fact(EHJSONMember(embedding, "cxx_runtime"), "product"), NULL, 0, its, sizeof its);
            forAddon = addons < lack;
            if (forAddon) lack = addons;
        }
        // a strict app runs on its own major alone, so what another one lacks is not why it can't
        if (lack > nearest && (isOwn || !EHReceiptIsStrict(receipt))) nearest = lack;
        EHJSONFree(embedding);
        if (lack != LacksNothing) {
            char which[64] = "";
            if (forAddon) snprintf(which, sizeof which, "node%.*s won't do, because ", (int)strcspn(floor, "."), floor);
            EHTextAdd(&t, t.length ? "; " : "");
            EHTextAdd(&t, which);
            EHTextAdd(&t, forAddon ? its : what);
            continue;
        }
        if (isOwn) own = node;
        if (!highest || EHVersionOrder(floor, highest) > 0) { highest = floor; best = node; }
    }
    if (own || (best && !EHReceiptIsStrict(receipt))) {
        free(t.text);
        *requirement = NULL;
        *chosen = own ? own : best;
        return 1;
    }
    *requirement = Words[nearest];
    EHRefused(why, size, "chosen: the app was converted for Node %.32s%s%s%s", recorded, listed ? "" : ", which this runtime doesn't take", t.length ? ": " : "",
              t.text && !t.failed ? t.text : "");
    free(t.text);
    return 0;
}

int EHLaunchWithdrawn(const EHContent *content, const EHReceipt *receipt, EHJSON **names, char *why, size_t size) {
    const EHJSON *adaptations = EHAt(EHReceiptRoot(receipt), F(receipt, "adaptations")), *entry;
    int64_t latest = 0;
    size_t found = 0;
    EHText t = {0};
    if (why && size) why[0] = 0;
    EHTextAdd(&t, "[");
    // the vocabulary is sorted by name, and has 1,000 entries at most
    for (entry = EHJSONFirst(EHContentVocabulary(content)); entry; entry = EHJSONNext(entry)) {
        const EHJSON *mark = EHAt(entry, F(entry, "withdrawn")), *a = mark ? EHJSONFirst(adaptations) : NULL;
        const char *name = EHTextAt(entry, F(entry, "name"));
        while (a && strcmp(EHTextAt(a, F(adaptation, "entry")), name)) a = EHJSONNext(a);
        if (!a) continue;
        if (EHJSONInteger(mark) > latest) latest = EHJSONInteger(mark);
        if (found++) EHTextAdd(&t, ",");
        EHTextString(&t, name);
    }
    EHTextAdd(&t, "]");
    *names = t.failed ? NULL : EHJSONParse(t.text, t.length, 1, NULL, 0);
    int ok = *names && (!found || !EHReceiptIsStrict(receipt));
    if (!*names) EHRefused(why, size, "withdrawn: no memory");
    else if (!ok)
        EHRefused(why, size, "withdrawn: the app calls %.400s, which this runtime has withdrawn: convert it again, with a Drydock whose content is C = %lld or later",
                  t.text, (long long)latest);
    free(t.text);
    return ok;
}

// By id, and then by the status, as text
static int byId(const void *a, const void *b) {
    const EHJSON *x = *(const EHJSON *const *)a, *y = *(const EHJSON *const *)b;
    int order = strcmp(EHTextAt(x, F(id-finding, "id")), EHTextAt(y, F(id-finding, "id")));
    return order ? order : strcmp(EHTextAt(x, F(id-finding, "status")), EHTextAt(y, F(id-finding, "status")));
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
    const char *first = "", *was = "", *is = NULL;
    EHText t = {0};
    *worse = NULL;
    if (why && size) why[0] = 0;
    if (!all) return EHRefused(why, size, "statuses: no memory");
    // spec: receiptlib.check_statuses -- one with candidates has no status. An adapted use relies on the vocabulary's entry, and an
    //       unsupported one on nothing
    for (const EHJSON *f = EHJSONFirst(findings); f; f = EHJSONNext(f)) {
        const char *outcome = EHTextAt(f, F(id-finding, "outcome"));
        if (EHAt(f, F(id-finding, "id")) && strcmp(outcome, "unsupported") && strcmp(outcome, "will-adapt")) all[count++] = f;
    }
    qsort(all, count, sizeof *all, byId);
    EHTextAdd(&t, "[");
    for (size_t i = 0; i < count; i++) {
        const char *id = EHTextAt(all[i], F(id-finding, "id")), *before = EHTextAt(all[i], F(id-finding, "status"));
        const char *now = EHContentStatus(content, id, EHReceiptVersion(receipt));
        if (rank(now) <= rank(before) || (i && !byId(&all[i], &all[i - 1]))) continue;
        if (!found++) { first = id; was = before; is = now; }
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
