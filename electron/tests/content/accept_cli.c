// spec: electron/runtime/content/*.h -- the C reader and acceptance, one JSON request a line on standard input and one
//       JSON answer a line on standard output, for test_accept_c.py to compare with the Python reference
#define _DEFAULT_SOURCE        // getline, under -std=c11 on Linux
#include "EHAccept.h"
#include "EHDisk.h"
#include "EHLaunch.h"
#include "EHNames.h"
#include "EHShape.h"

#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>

enum { FaultStatus = 70 };

static void say(const char *key, const char *text) {
    printf("\"%s\":\"", key);
    for (const unsigned char *p = (const unsigned char *)text; *p; p++) {
        if (*p < 0x20 || *p == '"' || *p == '\\') printf("\\u%04x", *p);
        else putchar(*p);
    }
    printf("\"");
}

static void answer(int ok, const char *why) {
    printf("{\"ok\":%s,", ok ? "true" : "false");
    say("why", why);
    printf("}\n");
}

static int digit(char c) { return c >= 'a' ? c - 'a' + 10 : c - '0'; }

// The bytes go in a block of exactly their size, so a sanitizer or a guard page sees a read past them.
static char *block(const char *hex, size_t *length) {
    size_t n = hex ? strlen(hex) / 2 : 0;
    char *out = malloc(n);
    if (n && !out) exit(3);
    for (size_t i = 0; i < n; i++) out[i] = (char)(digit(hex[2 * i]) * 16 + digit(hex[2 * i + 1]));
    *length = n;
    return out;
}

// spec: the stage 2 plan's Global Constraints -- a test crashes no program outside the guest, so that a fault here leaves no
//       crash report. AddressSanitizer has a handler of its own, which says more
#if defined(__has_feature)
#if __has_feature(address_sanitizer)
#define __SANITIZE_ADDRESS__ 1
#endif
#endif
#ifdef __SANITIZE_ADDRESS__
static void catchFaults(void) {}
#else
static void fault(int number) {
    static const char said[] = "accept_cli: it was stopped by a fault\n";
    if (write(STDERR_FILENO, said, sizeof said - 1) < 0) _exit(FaultStatus + 1);
    _exit(number ? FaultStatus : 0);
}

static void catchFaults(void) {
    static char stack[65536];       // of its own, for a fault that is the stack's end
    static const int numbers[] = {SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE, SIGABRT};
    stack_t s = {.ss_sp = stack, .ss_size = sizeof stack};
    struct sigaction a = {.sa_handler = fault, .sa_flags = SA_ONSTACK};
    if (sigaltstack(&s, NULL)) exit(3);
    for (size_t i = 0; i < sizeof numbers / sizeof *numbers; i++) if (sigaction(numbers[i], &a, NULL)) exit(3);
}
#endif

static void json(const EHJSON *request) {
    char why[200] = "unset";
    size_t length = 0;
    char *bytes = block(EHJSONString(EHJSONMember(request, "hex")), &length);
    EHJSON *value = EHJSONParse(bytes, length, EHJSONIs(EHJSONMember(request, "canonical"), 1), why, sizeof why);
    free(bytes);
    if (!value) { answer(0, why); return; }
    char *text = EHJSONText(value);
    printf("{\"ok\":true,");
    say("text", text);
    printf("}\n");
    free(text);
    EHJSONFree(value);
}

typedef struct Opened { struct Opened *next; char *directory; EHContent *content; } Opened;
static Opened *opened;
static const EHContent *content;
static EHReceipt *receipt;
static EHAppState *app;

static const EHJSON *of(const EHJSON *request, const char *name) { return EHJSONMember(request, name); }
static const char *text(const EHJSON *request, const char *name) { return EHJSONString(EHJSONMember(request, name)); }

// Each directory is opened once, and stays open. No directory is the content built in.
static void useContent(const EHJSON *request) {
    char why[300] = "unset";
    const char *directory = text(request, "directory");
    if (!directory) {
        content = EHContentBuiltIn();
        answer(content != NULL, content ? "" : "the built-in content is not whole");
        return;
    }
    Opened *o = opened;
    while (o && strcmp(o->directory, directory)) o = o->next;
    if (!o) {
        EHContent *c = EHContentOpen(directory, why, sizeof why);
        if (!c) { answer(0, why); return; }
        o = malloc(sizeof *o);
        if (!o || !(o->directory = malloc(strlen(directory) + 1))) exit(3);
        strcpy(o->directory, directory);
        o->content = c;
        o->next = opened;
        opened = o;
    }
    content = o->content;
    answer(1, "");
}

// Changes the open content, which is no longer the committed one, whatever its directory has.
static void beside(const EHJSON *request) {
    char why[400] = "unset";
    if (content == EHContentBuiltIn()) { answer(0, "the built-in content can't be changed"); return; }
    for (Opened *o = opened; o; o = o->next) {
        if (o->content != content) continue;
        char *requirements = EHJSONText(of(request, "requirements")), *vocabulary = EHJSONText(of(request, "vocabulary"));
        if (!requirements || !vocabulary) exit(3);
        int ok = EHContentBeside(o->content, "vocabulary.json", vocabulary, strlen(vocabulary), why, sizeof why) &&
                 EHContentBeside(o->content, "requirements.json", requirements, strlen(requirements), why, sizeof why);
        free(requirements);
        free(vocabulary);
        answer(ok, ok ? "" : why);
        return;
    }
}

static void configurations(void) {
    char why[1000] = "unset";
    const char *kind = "unset";
    EHJSON *preferences = NULL;
    int ok = EHAcceptConfigurations(content, receipt, &kind, &preferences, why, sizeof why);
    char *list = EHJSONText(preferences);
    printf("{\"ok\":%s,", ok ? "true" : "false");
    if (kind) say("kind", kind);
    else printf("\"kind\":null");
    printf(",\"preferences\":%s,", list ? list : "null");
    free(list);
    EHJSONFree(preferences);
    say("why", why);
    printf("}\n");
}

static void statuses(void) {
    char why[1000] = "unset";
    EHJSON *worse = NULL;
    int ok = EHLaunchStatuses(content, receipt, &worse, why, sizeof why);
    char *list = EHJSONText(worse);
    printf("{\"ok\":%s,\"worse\":%s,", ok ? "true" : "false", list ? list : "null");
    say("why", why);
    printf("}\n");
    free(list);
    EHJSONFree(worse);
}

static void withdrawn(void) {
    char why[1000] = "unset";
    EHJSON *names = NULL;
    int ok = EHLaunchWithdrawn(content, receipt, &names, why, sizeof why);
    char *list = EHJSONText(names);
    printf("{\"ok\":%s,\"names\":%s,", ok ? "true" : "false", list ? list : "null");
    say("why", why);
    printf("}\n");
    free(list);
    EHJSONFree(names);
}

// The request's `installed`, each with `embedding` in hexadecimal, or null. ALONE: the first by itself, by the rule installed
static void word(const char *requirement) {
    if (requirement) say("requirement", requirement);
    else printf("\"requirement\":null");
    printf(",");
}

static void chosen(const EHJSON *request, int alone) {
    enum { Most = 20 };
    EHInstalled installed[Most];
    char *texts[Most], why[1500] = "unset";
    size_t count = 0;
    for (const EHJSON *i = EHJSONFirst(of(request, "installed")); i && count < Most; i = EHJSONNext(i), count++) {
        size_t length = 0;
        texts[count] = text(i, "embedding") ? block(text(i, "embedding"), &length) : NULL;
        installed[count] = (EHInstalled){EHJSONInteger(of(i, "major")), texts[count], length, text(i, "product"), text(i, "version")};
    }
    const EHInstalled *one = installed;
    const char *requirement = alone ? NULL : "unset";
    int ok = alone ? EHLaunchInstalled(content, installed, why, sizeof why) :
        EHLaunchChosen(content, receipt, installed, count, &one, &requirement, why, sizeof why);
    if (!alone && (ok ? !one || requirement : one || !requirement)) exit(4);
    printf("{\"ok\":%s,\"major\":%lld,", ok ? "true" : "false", one ? (long long)one->major : -1);
    word(requirement);
    say("why", why);
    printf("}\n");
    while (count) free(texts[--count]);
}

static void node(const EHJSON *request) {
    char why[1000] = "unset";
    int differs = 2, ok = EHLaunchNode(receipt, text(request, "node"), &differs, why, sizeof why);
    printf("{\"ok\":%s,\"differs\":%s,", ok ? "true" : "false", differs ? "true" : "false");
    say("why", why);
    printf("}\n");
}

static void addons(const EHJSON *request) {
    char why[1000] = "";
    const char *requirement = "unset";
    int ok = EHLaunchAddons(receipt, EHJSONInteger(of(request, "napi")), EHJSONInteger(of(request, "modules")), text(request, "product"),
                            text(request, "version"), &requirement, why, sizeof why);
    printf("{\"ok\":%s,", ok ? "true" : "false");
    word(requirement);
    say("why", why);
    printf("}\n");
}

static void fold(const char *name, size_t length) {
    uint16_t *units = malloc((3 * length + 1) * sizeof *units);
    if (!units) exit(3);
    size_t n = EHNameFold(name, length, units);
    printf("[");
    for (size_t i = 0; i < n; i++) printf("%s%u", i ? "," : "", units[i]);
    printf("]\n");
    free(units);
}

// Where the disk has a file, as the receipt would name it, and whether ROOM is respected.
static void path(const EHJSON *request) {
    int (*of_)(const char *, const char *, char *, size_t) = !strcmp(text(request, "from"), "payload") ? EHPayloadPath : EHBundlePath;
    const char *resources = text(request, "resources"), *file = text(request, "path");
    char out[2000] = "unset";
    int ok = of_(resources, file, out, sizeof out);
    size_t n = strlen(out);
    char *exact = malloc(n + 1);
    if (!exact) exit(3);
    int fits = of_(resources, file, exact, n + 1) == ok && !strcmp(exact, out), less = of_(resources, file, exact, n);
    if (!fits || less || (n && exact[0])) exit(4);
    free(exact);
    answer(ok, out);
}

static void take(EHReceipt *r, const char *why) {
    EHAppStateFree(app);
    EHReceiptFree(receipt);
    receipt = r;
    app = EHAppStateMake(content, receipt);
    if (r && !app) exit(3);
    answer(r != NULL, r ? "" : why);
}

static void creation(const EHJSON *request) {
    char why[2000] = "unset", id[64] = "unset";
    EHJSON *effective = NULL;
    int ok = EHAcceptCreation(app, of(request, "creation"), id, &effective, why, sizeof why);
    char *value = EHJSONText(effective ? effective : &EHJSONNull);
    if (!value) exit(3);
    char *names = EHJSONText(EHAcceptNames(app));
    printf("{\"class\":\"%s\",\"effective\":%s,\"names\":%s,\"ok\":%s,", id, value, names ? names : "null", ok ? "true" : "false");
    free(names);
    say("why", why);
    printf("}\n");
    free(value);
    EHJSONFree(effective);
}

static void explain(const EHJSON *request) {
    char why[300] = "unset";
    EHJSON *e = EHAcceptExplain(app, of(request, "creation"), why, sizeof why);
    if (!e) { answer(0, why); return; }
    char *value = EHJSONText(e);
    printf("{\"ok\":true,\"said\":%s}\n", value);
    free(value);
    EHJSONFree(e);
}

// Every start of a receipt, each in a block of its own size, and how many of them are read. 0 is right.
static void truncations(const EHJSON *request) {
    size_t length = 0;
    char why[300], *bytes = block(text(request, "hex"), &length);
    int json = 0, receipts = 0;
    for (size_t n = 0; n < length; n++) {
        char *part = malloc(n);
        if (n && !part) exit(3);
        if (n) memcpy(part, bytes, n);
        for (int canonical = 0; canonical < 2; canonical++) {
            EHJSON *value = EHJSONParse(part, n, canonical, why, sizeof why);
            json += value != NULL;
            EHJSONFree(value);
        }
        EHReceipt *r = EHReceiptRead(part, n, content, why, sizeof why);
        receipts += r != NULL;
        EHReceiptFree(r);
        free(part);
    }
    free(bytes);
    printf("{\"json\":%d,\"receipts\":%d,\"tried\":%zu}\n", json, receipts, length);
}

static void embedded(void) {
    printf("{");
    for (size_t i = 0; i < EHContentEmbeddedCount; i++) {
        char hash[65];
        EHSHA256(EHContentEmbedded[i].bytes, EHContentEmbedded[i].length, hash);
        printf("%s\"%s\":\"%s\"", i ? "," : "", EHContentEmbedded[i].name, hash);
    }
    printf("}\n");
}

static void one(const char *op, const EHJSON *request) {
    char why[2000] = "unset", hash[65];
    size_t length = 0;
    if (!strcmp(op, "json")) json(request);
    else if (!strcmp(op, "content")) useContent(request);
    else if (!strcmp(op, "beside")) beside(request);
    else if (!strcmp(op, "embedded")) embedded();
    else if (!strcmp(op, "fold")) {
        if (text(request, "name")) { fold(text(request, "name"), strlen(text(request, "name"))); return; }
        char *bytes = block(text(request, "hex"), &length);
        fold(bytes, length);
        free(bytes);
    }
    else if (!strcmp(op, "statuses")) statuses();
    else if (!strcmp(op, "configurations")) configurations();
    else if (!strcmp(op, "withdrawn")) withdrawn();
    else if (!strcmp(op, "installed")) chosen(request, 1);
    else if (!strcmp(op, "chosen")) chosen(request, 0);
    else if (!strcmp(op, "fits")) answer(EHContentFits(content, text(request, "id"), text(request, "world")), "");
    else if (!strcmp(op, "scheme-wk")) answer(EHSchemePrivilegesMatchWK(text(request, "item")), "");
    else if (!strcmp(op, "same-name")) answer(EHNameSame(text(request, "a"), text(request, "b")), "");
    else if (!strcmp(op, "path")) path(request);
    else if (!strcmp(op, "node")) node(request);
    else if (!strcmp(op, "sha256")) {
        char *bytes = block(text(request, "hex"), &length);
        EHSHA256(bytes, length, hash);
        free(bytes);
        answer(1, hash);
    } else if (!strcmp(op, "version")) {
        const char *a = text(request, "a"), *b = text(request, "b");
        int ok = EHIsVersion(a) && EHIsVersion(b), order = ok ? EHVersionOrder(a, b) : 0;
        answer(ok, order < 0 ? "<" : order ? ">" : "=");
    } else if (!strcmp(op, "receipt")) {
        char *bytes = block(text(request, "hex"), &length);
        EHReceipt *r = EHReceiptRead(bytes, length, content, why, sizeof why);
        free(bytes);
        take(r, why);
    } else if (!strcmp(op, "open")) {
        EHReceipt *r = EHReceiptOpen(text(request, "resources"), content, why, sizeof why);
        take(r, why);
    } else if (!strcmp(op, "start")) {
        EHReceipt *r = EHReceiptOpenFor(text(request, "executable"), content, why, sizeof why);
        take(r, why);
    } else if (!strcmp(op, "truncations")) truncations(request);
    else if (!strcmp(op, "create")) creation(request);
    else if (!strcmp(op, "explain")) explain(request);
    else {
        int ok = 0;
        if (!strcmp(op, "use")) ok = EHAcceptAppUse(app, text(request, "name"), of(request, "item"), why, sizeof why);
        else if (!strcmp(op, "switch")) ok = EHAcceptSwitch(app, text(request, "name"), text(request, "value"), why, sizeof why);
        else if (!strcmp(op, "argument")) ok = EHAcceptArgument(app, text(request, "argument"), why, sizeof why);
        else if (!strcmp(op, "presented")) {
            EHMeasured real = {text(request, "node"), text(request, "osRelease"), text(request, "systemVersion")};
            ok = EHLaunchPresented(content, receipt, &real, why, sizeof why);
        } else if (!strcmp(op, "addons")) {
            addons(request);
            return;
        } else if (!strcmp(op, "matches")) ok = EHShapeMatches(text(request, "pattern"), text(request, "text"));
        else if (!strcmp(op, "floors")) {
            snprintf(why, sizeof why, "%s %s", EHReceiptWebKit(receipt), EHJSONString(of(of(EHContentRequirements(content), "webkit"), "floor")));
            ok = 1;
        } else { fprintf(stderr, "accept_cli: no operation %s\n", op); exit(3); }
        answer(ok, why);
    }
}

int main(int count, char **arguments) {
    catchFaults();
    // reads the byte after a block, which whatever watches the readers must see
    if (count == 2 && !strcmp(arguments[1], "--read-past")) {
        // Read through a runtime pointer. With a known allocation GCC 14
        // reports the object size before ASan can check the heap boundary.
        volatile char *volatile p = malloc(31);
        if (!p) return 3;
        p[0] = 1;
        return p[31] & 0;
    }
    char *line = NULL, why[200];
    size_t room = 0;
    ssize_t got;
    while ((got = getline(&line, &room, stdin)) > 0) {
        EHJSON *request = EHJSONParse(line, (size_t)got, 0, why, sizeof why);
        const char *op = EHJSONString(EHJSONMember(request, "op"));
        if (!op) { answer(0, why); fprintf(stderr, "accept_cli: a request it cannot read: %s\n", why); return 3; }
        one(op, request);
        fflush(stdout);
        EHJSONFree(request);
    }
    free(line);
    EHAppStateFree(app);
    EHReceiptFree(receipt);
    while (opened) {
        Opened *next = opened->next;
        EHContentFree(opened->content);
        free(opened->directory);
        free(opened);
        opened = next;
    }
    return 0;
}
