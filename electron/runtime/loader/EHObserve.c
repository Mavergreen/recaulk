#define _DEFAULT_SOURCE         // flock and usleep, under -std=c11 on Linux
#include "EHObserve.h"
#include "EHReceipt.h"
#include "EHSchema.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <pwd.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

// PROVISIONAL: every name that a line has is here and in the schema, and nowhere else.
#define Time "time"
#define Receipt "receipt"
#define Runtime "runtime"
#define RuntimeBuild "build"
#define RuntimeInterface "interface"
#define RuntimeContent "content"
#define WebKit "webkit"
#define Node "node"
#define NodeVersion "version"
#define NodeModules "modules"
#define Mip "mip"
#define Event "event"
#define Kind "kind"
#define Count "count"
#define Entry "entry"
#define EntryUsed "entry-used"
#define Failure "failure"
#define Ignored "ignored"
#define Attribute "attribute"
#define LaunchSwitches "launch-switches"
#define LinesDropped "lines-dropped"
#define Unrecorded "unrecorded"
typedef enum { Word, Number, Names, Truth } FieldIs;
static const struct { const char *name; size_t at; FieldIs is; } EventFields[] = {
    {"creation", offsetof(EHEvent, creation), Word}, {"class", offsetof(EHEvent, class), Word},
    {"reason", offsetof(EHEvent, reason), Word}, {Attribute, offsetof(EHEvent, attribute), Word},
    {"record", offsetof(EHEvent, record), Word}, {"requirement", offsetof(EHEvent, requirement), Word},
    {Entry, offsetof(EHEvent, entry), Word}, {"status", offsetof(EHEvent, status), Word},
    {Failure, offsetof(EHEvent, failure), Word}, {"origin", offsetof(EHEvent, origin), Word},
    {"message", offsetof(EHEvent, message), Word}, {Count, offsetof(EHEvent, count), Number},
    {"preferences", offsetof(EHEvent, preferences), Names}, {"refused", offsetof(EHEvent, refused), Truth}};

static const char SchemaFile[] = "observation-schema.json", File[] = "observations.jsonl";
enum { MaxFile = 1 << 20, OldFiles = 2, LockTries = 1000, LockMicroseconds = 1000, MaxLine = 4096 };

// for one thread at a time
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static int64_t dropped;
static int busy;                // the last lock wasn't to be had, so the next line doesn't wait for it
static EHText used;             // the kinds and entries that are written once, a newline before and after each

// Makes ~/Library/Logs/ID/drydock-electron where it isn't there.
static int directory(const char *id, char path[PATH_MAX]) {
    const char *home = getenv("HOME");
    struct passwd *user = home && home[0] == '/' ? NULL : getpwuid(getuid());
    if (user) home = user->pw_dir;
    if (!home || home[0] != '/') return 0;
    const char *parts[] = {home, "/Library", "/Logs", "/", id, "/drydock-electron"};
    size_t at = 0;
    for (size_t i = 0; i < sizeof parts / sizeof *parts; i++) {
        int n = snprintf(path + at, PATH_MAX - at, "%s", parts[i]);
        if (n < 0 || (size_t)n >= PATH_MAX - at) return 0;
        at += (size_t)n;
        if (i && i != 3) mkdir(path, 0700);     // if this fails, opening what is in it fails too
    }
    return 1;
}

static int named(char to[PATH_MAX], const char *in, int old) {
    int n = old ? snprintf(to, PATH_MAX, "%s/%s.%d", in, File, old) : snprintf(to, PATH_MAX, "%s/%s", in, File);
    return n > 0 && n < PATH_MAX;
}

// The directory holds the lock, not the file, because the file is renamed.
static int locked(const char *path) {
    int d = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (d < 0) return -1;
    for (int i = 0; flock(d, LOCK_EX | LOCK_NB); i++) {
        if (errno != EINTR && (errno != EWOULDBLOCK || busy || i == LockTries)) {
            busy |= errno == EWOULDBLOCK;
            close(d);
            return -1;
        }
        usleep(LockMicroseconds);
    }
    busy = 0;
    return d;
}

static int openFile(const char *path, off_t *size) {
    // O_NONBLOCK: a FIFO would otherwise wait for a reader
    int f = open(path, O_RDWR | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0600);
    struct stat s;
    if (f >= 0 && !fstat(f, &s) && S_ISREG(s.st_mode)) return *size = s.st_size, f;
    if (f >= 0) close(f);
    return -1;
}

// TEXT is a line without its newline. The caller has the lock.
static int append(const char *in, const char *text) {
    char path[PATH_MAX], older[PATH_MAX], line[MaxLine + 1], last = '\n';
    off_t size;
    size_t length = strlen(text);
    if (length >= MaxLine || !named(path, in, 0)) return 0;
    int f = openFile(path, &size);
    if (f < 0) return 0;
    if (size > 0 && size + (off_t)length + 2 > MaxFile) {
        close(f);
        for (int i = OldFiles; i; i--)
            if (!named(older, in, i) || !named(path, in, i - 1) || (rename(path, older) && errno != ENOENT)) return 0;
        if (!named(path, in, 0) || (f = openFile(path, &size)) < 0) return 0;
    }
    // what a crash left without an end must not swallow this line
    int torn = size > 0 && (pread(f, &last, 1, size - 1) != 1 || last != '\n');
    int n = snprintf(line, sizeof line, "%s%s\n", torn ? "\n" : "", text);
    ssize_t wrote = write(f, line, (size_t)n);
    if (wrote > 0 && wrote != n && ftruncate(f, size)) {}   // then the next line sees that this one has no end
    close(f);
    return wrote == n;
}

// spec: contentlib.got_worse -- NOW may be null, which is worse than all
static int gotWorse(const EHJSON *before, const EHJSON *now) {
    static const char *const order[] = {"full", "partial", "unverified", "unavailable"};
    int a = 0, b = 0;
    while (a < 4 && EHJSONString(before) && strcmp(order[a], EHJSONString(before))) a++;
    while (b < 4 && !(EHJSONString(now) && !strcmp(order[b], EHJSONString(now)))) b++;
    return b > a;
}

static int isLine(const EHJSON *line) {
    const EHJSON *event = EHJSONMember(line, Event);
    if (!EHFits(EHProvisional(SchemaFile), NULL, line)) return 0;
    return strcmp(EHJSONString(EHJSONMember(event, Kind)), "status-worse") ||
           gotWorse(EHJSONMember(event, "before"), EHJSONMember(event, "now"));
}

// LINE, which fits the schema, with another event: how many were lost.
static char *lossLine(const EHJSON *line) {
    char event[100];
    EHText t = {0};
    snprintf(event, sizeof event, "{\"" Count "\":%lld,\"" Kind "\":\"" LinesDropped "\"}", (long long)dropped);
    for (const EHJSON *m = EHJSONFirst(line); m; m = EHJSONNext(m)) {
        EHTextAdd(&t, t.length ? "," : "{");
        EHTextString(&t, EHJSONKey(m));
        EHTextAdd(&t, ":");
        if (strcmp(EHJSONKey(m), Event)) EHTextValue(&t, m);
        else EHTextAdd(&t, event);
    }
    EHTextAdd(&t, "}");
    if (!t.failed) return t.text;
    free(t.text);
    return NULL;
}

static int put(const char *bundleId, const EHJSON *line) {
    char path[PATH_MAX];
    if (!EHIsBundleId(bundleId) || !isLine(line) || !directory(bundleId, path)) return 0;
    char *text = EHJSONText(line), *loss = dropped ? lossLine(line) : NULL;
    int d = text && (loss || !dropped) ? locked(path) : -1, ok = 0;
    if (d >= 0) {
        if (loss && append(path, loss)) dropped = 0;
        ok = !dropped && append(path, text);
        close(d);
    }
    free(loss);
    free(text);
    return ok;
}

int EHObserve(const char *bundleId, const EHJSON *line) {
    const EHJSON *event = EHJSONMember(line, Event);
    const char *kind = EHJSONString(EHJSONMember(event, Kind)), *entry = EHJSONString(EHJSONMember(event, Entry));
    char mark[200];
    // spec: observation-schema.json, rule bounded. `ignored` is only proposed, and until the schema has it no such line fits
    const char *failure = EHJSONString(EHJSONMember(event, Failure));
    int single = kind && entry && (!strcmp(kind, EntryUsed) || (!strcmp(kind, Failure) && failure && !strcmp(failure, Ignored)));
    int n = single ? snprintf(mark, sizeof mark, "\n%s %s\n", kind, entry) : 0, ok;
    int once = n > 0 && (size_t)n < sizeof mark;
    pthread_mutex_lock(&lock);
    if (once && used.text && strstr(used.text, mark)) ok = 1;
    else if ((ok = put(bundleId, line))) {
        if (once) EHTextAdd(&used, mark);
    } else dropped++;
    pthread_mutex_unlock(&lock);
    return ok ? 0 : -1;
}

static void member(EHText *t, const char *name) {
    EHTextAdd(t, t->text && t->text[t->length - 1] != '{' ? "," : "");
    EHTextString(t, name);
    EHTextAdd(t, ":");
}

static void word(EHText *t, const char *name, const char *text) {
    member(t, name);
    if (text) EHTextString(t, text);
    else EHTextAdd(t, "null");
}

static void number(EHText *t, const char *name, int64_t n) {
    char text[32];
    member(t, name);
    snprintf(text, sizeof text, "%lld", (long long)n);
    EHTextAdd(t, text);
}

// In the order of the content's list, which is sorted.
static int preferences(EHText *t, const char *name, const EHJSON *names) {
    const EHJSON *all = EHJSONMember(EHContentFile(EHContentBuiltIn(), "preferences.json"), "preferences");
    int count = 0;
    member(t, name);
    EHTextAdd(t, "[");
    for (const EHJSON *p = EHJSONFirst(all); p; p = EHJSONNext(p)) {
        const char *known = EHJSONString(EHJSONMember(p, "name"));
        if (!strcmp(known, "session") || !EHHas(names, known)) continue;
        EHTextAdd(t, count++ ? "," : "");
        EHTextString(t, known);
    }
    EHTextAdd(t, "]");
    return count;
}

static int hasEvent(const char *kind) {
    const EHJSON *types = EHJSONMember(EHProvisional(SchemaFile), "types");
    return EHJSONMember(EHJSONMember(EHJSONMember(types, Event), "of"), kind) != NULL;
}

int EHObserveEvent(const EHRun *run, const EHEvent *event) {
    int launchSwitches = event->kind && !strcmp(event->kind, LaunchSwitches);
    if (launchSwitches && !hasEvent(LaunchSwitches)) return 0;
    char now[32];
    time_t at = time(NULL);
    struct tm utc;
    int names = 0;
    if (!gmtime_r(&at, &utc) || !strftime(now, sizeof now, "%Y-%m-%dT%H:%M:%SZ", &utc)) now[0] = 0;
    EHText t = {0};
    EHTextAdd(&t, "{");
    word(&t, Time, now);
    word(&t, Receipt, run->receipt);
    member(&t, Runtime);
    EHTextAdd(&t, "{");
    word(&t, RuntimeBuild, run->build);
    number(&t, RuntimeInterface, EHInterface);
    number(&t, RuntimeContent, EHContentBuiltIn() ? EHContentNumber(EHContentBuiltIn()) : -1);
    EHTextAdd(&t, "}");
    word(&t, WebKit, run->webkit);
    member(&t, Node);
    if (run->node) {
        EHTextAdd(&t, "{");
        word(&t, NodeVersion, run->node);
        number(&t, NodeModules, run->modules);
        EHTextAdd(&t, "}");
    } else EHTextAdd(&t, "null");
    member(&t, Mip);
    EHTextAdd(&t, run->mip < 0 ? "null" : run->mip ? "true" : "false");
    member(&t, Event);
    EHTextAdd(&t, "{");
    word(&t, Kind, event->kind);
    for (size_t i = 0; i < sizeof EventFields / sizeof *EventFields; i++) {
        const char *field = (const char *)event + EventFields[i].at, *name = EventFields[i].name;
        const char *text = EventFields[i].is == Word ? *(const char *const *)(const void *)field : NULL;
        // spec: observation-schema.json, configuration-refused -- the two that must be there even when they say nothing
        int refused = event->kind && !strcmp(event->kind, "configuration-refused");
        if (EventFields[i].is == Names) {
            if (refused || event->preferences) names = preferences(&t, name, event->preferences);
        } else if (EventFields[i].is == Number) {
            if (event->count) number(&t, name, event->count);
        } else if (EventFields[i].is == Truth) {
            if (!launchSwitches) continue;
            member(&t, name);
            EHTextAdd(&t, event->refused ? "true" : "false");
        } else if (!strcmp(name, Attribute)) {
            if (text || refused) word(&t, name, EHIsKnown("attribute", text) ? text : NULL);
        } else if (text) word(&t, name, text);
    }
    EHTextAdd(&t, "}}");
    int result = 0;
    if (!event->kind || strcmp(event->kind, Unrecorded) || !event->preferences || names) {
        EHJSON *line = t.failed ? NULL : EHJSONParse(t.text, t.length, 0, NULL, 0);
        result = EHObserve(run->bundleId, line);
        EHJSONFree(line);
    }
    free(t.text);
    return result;
}
