#import "EHAcceptance.h"
#include "EHDisk.h"
#include <errno.h>
#include <limits.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <xlocale.h>

NSString *const EHAcceptanceErrorDomain = @"EHAcceptance";
enum { WhySize = 1000, SecondsToFinish = 2 };
static const char Switches[] = "switches", SessionPreloads[] = "session_preloads", Partition[] = "partition";

// C0 has no class with measured persistent storage. Keep the receipt's constraint even for standalone sessions.
static BOOL isHeldBack(const EHAppState *state, const char *partition, const char *classId) {
    return !strncmp(partition, "persist:", 8) && !EHAllowsPersistentPartition(state, classId);
}
static NSString *const HeldBack = @"A partition whose name starts with persist: isn't available in this converted app";

// NO, with the error. DESCRIPTION is for the app, WHY is the C library's or the host's.
static BOOL refuse(NSError **error, NSString *description, const char *why) {
    if (error) *error = [NSError errorWithDomain:EHAcceptanceErrorDomain code:1 userInfo:@{
        NSLocalizedDescriptionKey: description, NSLocalizedFailureReasonErrorKey: (why ? @(why) : nil) ?: description}];
    return NO;
}
static BOOL unreadable(NSError **error, NSString *what) {
    return refuse(error, [NSString stringWithFormat:@"%@ can't be read", what], "the host gave something of another type or shape");
}

// Whether the C library had no memory, which says nothing of the app: it is refused, with no observation.
static BOOL isMemory(const char *why) {
    static const char none[] = "no memory";
    size_t n = strlen(why), of = strlen(none);
    return n >= of && !strcmp(why + n - of, none);
}

static BOOL isHere(NSError **error) {
    return pthread_main_np() || refuse(error, @"This can't be decided now", "it was asked on another thread than the main one");
}

// NULL: it isn't text, or C can't hold all of it. Good for as long as the autorelease pool.
static const char *textOf(id x) {
    if (![x isKindOfClass:[NSString class]]) return NULL;
    NSString *string = x;
    const char *text = [string UTF8String];
    return text && strlen(text) == [string lengthOfBytesUsingEncoding:NSUTF8StringEncoding] ? text : NULL;
}

@interface EHAcceptedCreation () {
@public
    NSDictionary *_preferences;
    NSString *_kind, *_class;
    EHJSON *_unrecorded, *_asked;       // the second is the creation itself, for its popups
    BOOL _made;
}
@end

@implementation EHAcceptedCreation
- (NSDictionary *)preferences { return [[_preferences retain] autorelease]; }
- (void)dealloc {
    [_preferences release];
    [_kind release];
    [_class release];
    EHJSONFree(_unrecorded);
    EHJSONFree(_asked);
    [super dealloc];
}
@end

// NO: X isn't JSON, or is nested deeper than the reader takes, as a list in itself is.
// platform: 10.9's NSJSONSerialization writes 1.0 / 3 as another number, and raises at half a surrogate pair (measured)
static BOOL add(EHText *to, id x, int depth) {
    const char *text = textOf(x);
    char number[64];
    if (depth > EHJSONMaxDepth) return NO;
    if (text) EHTextString(to, text);
    else if (x == [NSNull null]) EHTextAdd(to, "null");
    else if ([x isKindOfClass:[EHAcceptedCreation class]]) EHTextValue(to, ((EHAcceptedCreation *)x)->_asked);
    else if (x == (id)kCFBooleanTrue || x == (id)kCFBooleanFalse) EHTextAdd(to, x == (id)kCFBooleanTrue ? "true" : "false");
    else if ([x isKindOfClass:[NSNumber class]]) {
        NSNumber *numeric = x;
        if (!isfinite([numeric doubleValue])) return NO;
        BOOL isDouble = CFNumberIsFloatType((CFNumberRef)x) != 0;
        if (isDouble) snprintf_l(number, sizeof number, NULL, "%.17g", [numeric doubleValue]);
        EHTextAdd(to, isDouble ? number : [[numeric stringValue] UTF8String]);
    } else if ([x isKindOfClass:[NSArray class]]) {
        const char *before = "[";
        NSArray *items = x;
        for (id i in items) {
            EHTextAdd(to, before);
            if (!add(to, i, depth + 1)) return NO;
            before = ",";
        }
        EHTextAdd(to, [items count] ? "]" : "[]");
    } else if ([x isKindOfClass:[NSDictionary class]]) {
        const char *before = "{";
        NSDictionary *entries = x;
        for (id key in entries) {
            const char *name = textOf(key);
            if (!name) return NO;
            EHTextAdd(to, before);
            EHTextString(to, name);
            EHTextAdd(to, ":");
            if (!add(to, entries[key], depth + 1)) return NO;
            before = ",";
        }
        EHTextAdd(to, [entries count] ? "}" : "{}");
    } else return NO;
    return !to->failed;
}

// A copy of X, for EHJSONFree. NULL: it isn't JSON, or there is no memory.
static EHJSON *jsonOf(id x) {
    EHText t = {0};
    EHJSON *out = add(&t, x, 1) ? EHJSONParse(t.text, t.length, 0, NULL, 0) : NULL;
    free(t.text);
    return out;
}

// Of what the app gave for a preference: the names of those that aren't JSON, each with what it is, "" for one found here.
static NSString *const Unnamed = @"a name that can't be read";
enum { ExplicitDepth = 3, HookDepth = 6 };      // how deep in a creation a preference's value is

// A creation, or a hook's part of one, without `uncarried`. Each value that the app gave and that isn't JSON becomes one that
// no preference has, so that the C library refuses it wherever a class looks at it; and a preload one that isn't in the
// payload. nil: it can't be read, or there is no memory.
static NSMutableDictionary *carriedOf(NSDictionary *given, int depth, NSMutableDictionary *uncarried) {
    if (![given isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *explicit = given[@"explicit"], *left = given[@"uncarried"], *none = @{@"uncarried": @YES};
    NSMutableDictionary *whole = [NSMutableDictionary dictionaryWithDictionary:given], *kept = [NSMutableDictionary dictionary];
    [whole removeObjectForKey:@"uncarried"];
    if (![explicit isKindOfClass:[NSDictionary class]] || (left && ![left isKindOfClass:[NSDictionary class]])) return nil;
    for (id name in explicit) {
        EHText t = {0};
        BOOL named = textOf(name) != NULL, isJSON = named && add(&t, explicit[name], depth), failed = t.failed != 0;
        free(t.text);
        if (failed) return nil;
        kept[named ? name : Unnamed] = isJSON ? explicit[name] : none;
        if (!isJSON) uncarried[named ? name : Unnamed] = @"";
    }
    for (id name in left) {
        if (!textOf(name) || !textOf(left[name])) return nil;
        uncarried[name] = left[name];
        if ([name isEqual:@"preload"]) whole[name] = @NO;
        else kept[name] = none;
    }
    whole[@"explicit"] = kept;
    return whole;
}

// The same, with the hooks of a popup. Its opener is one that was accepted.
static NSDictionary *wholeOf(NSDictionary *creation, NSMutableDictionary *uncarried) {
    NSMutableDictionary *whole = carriedOf(creation, ExplicitDepth, uncarried), *hooks = [NSMutableDictionary dictionary];
    NSDictionary *from = whole[@"opener"];
    if (!whole || ![from isKindOfClass:[NSDictionary class]]) return whole;
    if (![from[@"creation"] isKindOfClass:[EHAcceptedCreation class]] || ![from[@"hooks"] isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *givenHooks = from[@"hooks"];
    for (id name in givenHooks) {
        NSDictionary *hook = carriedOf(givenHooks[name], HookDepth, uncarried);
        if (!hook) return nil;      // it can't be put in hooks: that raises
        hooks[name] = hook;
    }
    NSMutableDictionary *opener = [NSMutableDictionary dictionaryWithDictionary:from];
    opener[@"hooks"] = hooks;
    whole[@"opener"] = opener;
    return whole;
}

static NSString *namesOf(NSDictionary *uncarried) {
    NSMutableArray *each = [NSMutableArray array];
    for (NSString *name in [[uncarried allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *description = uncarried[name];
        [each addObject:name == Unnamed ? name : [description length] ? [NSString stringWithFormat:@"%@, which is %@", name, description]
                                               : [name stringByAppendingString:@", which can't be read"]];
    }
    return [each componentsJoinedByString:@"; "];
}

static EHJSON *copyOf(const EHJSON *value) {
    char *text = EHJSONText(value);
    EHJSON *copy = text ? EHJSONParse(text, strlen(text), 0, NULL, 0) : NULL;
    free(text);
    return copy;
}

// nil: no memory. Not NSJSONSerialization, so that each number is the double that the text says.
static id objectOf(const EHJSON *value) {
    BOOL isList = EHJSONTypeOf(value) == EHJSONIsArray;
    id all = nil;
    switch (EHJSONTypeOf(value)) {
        case EHJSONIsNull: return [NSNull null];
        case EHJSONIsBoolean: return EHJSONIs(value, 1) ? @YES : @NO;
        case EHJSONIsInteger: return @(EHJSONInteger(value));
        case EHJSONIsString: return @(EHJSONString(value));
        case EHJSONIsNumber: {
            char *text = EHJSONText(value);
            NSNumber *number = text ? @(strtod_l(text, NULL, NULL)) : nil;
            free(text);
            return number;
        }
        case EHJSONIsArray: case EHJSONIsObject: all = isList ? [NSMutableArray array] : [NSMutableDictionary dictionary];
    }
    for (const EHJSON *m = EHJSONFirst(value); m; m = EHJSONNext(m)) {
        id one = objectOf(m);
        if (!one) return nil;
        if (isList) [all addObject:one];
        else all[@(EHJSONKey(m))] = one;
    }
    return [[all copy] autorelease];
}

// The names in the words of an app's developer. "" where it is about none but the kind of creation itself.
static NSString *wordsOf(const EHJSON *names) {
    static const char *const handlers[] = {"navigation", "permission", "window_open"};
    NSMutableArray *words = [NSMutableArray array];
    for (const EHJSON *n = EHJSONFirst(names); n; n = EHJSONNext(n)) {
        const char *name = EHJSONString(n);
        if (!strcmp(name, "fixtures") || !strcmp(name, "kind")) continue;
        NSString *word = @(name);
        for (size_t i = 0; i < sizeof handlers / sizeof *handlers; i++)
            if (!strcmp(name, handlers[i])) word = [NSString stringWithFormat:@"its %@ handler", [word stringByReplacingOccurrencesOfString:@"_" withString:@"-"]];
        [words addObject:word];
    }
    return [words componentsJoinedByString:@", "];
}

// spec: electron/content/schemas/observation-schema.json, creation-reason -- which check of EHAcceptCreation's refused.
// NAMES is what it refused for, EXPLAINED what EHAcceptExplain says of the same creation.
static const char *reasonOf(const EHJSON *names, const EHJSON *explained) {
    const EHJSON *unread = EHJSONMember(explained, "unread");
    BOOL hasClass = EHJSONString(EHJSONMember(explained, "class")) != NULL, onlyUnread = hasClass || EHJSONCount(names);
    if (!strcmp(EHJSONString(EHJSONMember(explained, "outcome")), "refused")) return "always-refused";
    for (const EHJSON *n = EHJSONFirst(names); n; n = EHJSONNext(n))
        onlyUnread &= EHHas(unread, strcmp(EHJSONString(n), Partition) ? EHJSONString(n) : "session");
    if (onlyUnread && EHHas(unread, "session")) return "session";
    if (onlyUnread && EHHas(unread, "preload")) return "preload";
    return hasClass ? "not-recorded" : "no-class";
}

static NSString *const BecauseOf = @"This %s isn't available in this converted app because of: %@";

static NSString *descriptionOf(const char *kind, const char *reason, const EHJSON *names) {
    NSString *what = [NSString stringWithFormat:@"This %s", kind], *words = wordsOf(names);
    if (!strcmp(reason, "session")) return [what stringByAppendingString:@"'s session is from neither session.fromPartition nor session.defaultSession"];
    if (!strcmp(reason, "preload")) return [what stringByAppendingString:@"'s preload is not a file in the app"];
    if (!strcmp(reason, "not-recorded"))
        return [what stringByAppendingString:@"'s preferences, preload or session, taken together, weren't found when the app was converted"];
    if (!strcmp(reason, "always-refused") || ![words length]) return [what stringByAppendingString:@" isn't available in this converted app"];
    return [NSString stringWithFormat:BecauseOf, kind, words];
}

static BOOL hasParent(const char *path) {       // a name that is ".."
    for (const char *p = path; (p = strstr(p, "/..")); p += 3) if (!p[3] || p[3] == '/') return YES;
    return NO;
}

// Whether PATH, an absolute one, is surely in the payload: a file there, or one that is missing from a directory that is there.
// NO where that can't be told: a link that leads nowhere can lead outside later, and so can a ".." after a missing name.
static BOOL isInside(const char *resources, const char *path) {
    static const char *const roots[] = {"app", "app.asar", "app.asar.unpacked"};
    char at[PATH_MAX], real[PATH_MAX], root[PATH_MAX], out[PATH_MAX];
    struct stat s;
    if (EHPayloadPath(resources, path, out, sizeof out)) return YES;
    if (hasParent(path) || strlen(path) >= sizeof at) return NO;
    strcpy(at, path);
    // to the last name in it that is there, be it a link
    for (char *end; lstat(at, &s) && (errno == ENOENT || errno == ENOTDIR) && (end = strrchr(at, '/')) != at;) *end = 0;
    if (!realpath(at, real)) return NO;
    for (size_t i = 0; i < sizeof roots / sizeof *roots; i++) {
        int n = snprintf(out, sizeof out, "%s/%s", resources, roots[i]);
        if (n > 0 && (size_t)n < sizeof out && realpath(out, root) && !strcmp(root, real)) return YES;
    }
    return EHPayloadPath(resources, at, out, sizeof out) != 0;
}

@implementation EHAcceptance {
    EHAppState *_state;
    const EHStart *_start;
    dispatch_queue_t _writer;
    dispatch_group_t _lines;
    NSMutableSet *_outside;     // the session preloads that have their line
}

+ (EHAcceptance *)acceptanceWithState:(EHAppState *)state start:(const EHStart *)start {
    if (!isHere(NULL) || !state || !start || EHAppStateReceipt(state) != start->receipt) return nil;
    EHAcceptance *made = [[[self alloc] init] autorelease];
    made->_state = state;
    made->_start = start;
    made->_writer = dispatch_queue_create("dev.mavergreen.recaulk.observations", DISPATCH_QUEUE_SERIAL);
    made->_lines = dispatch_group_create();
    made->_outside = [[NSMutableSet alloc] init];
    return made;
}

- (void)dealloc {
    if (_writer) dispatch_release(_writer);
    if (_lines) dispatch_release(_lines);
    [_outside release];
    [super dealloc];
}

// EVENT's words must be constants. NAMES is its preferences, if its kind has any.
- (void)write:(EHEvent)event creation:(NSString *)creation class:(NSString *)class preferences:(const EHJSON *)names {
    EHJSON *copy = copyOf(names);
    if (names && !copy) return;     // [] would say that there were none
    const EHRun *run = &_start->run;
    dispatch_group_async(_lines, _writer, ^{
        @autoreleasepool {
            EHEvent line = event;
            line.creation = [creation UTF8String];
            line.class = [class UTF8String];
            line.preferences = copy;
            EHObserveEvent(run, &line);
            EHJSONFree(copy);
        }
    });
}
- (void)write:(EHEvent)event { [self write:event creation:nil class:nil preferences:NULL]; }

- (EHAcceptedCreation *)creation:(const EHJSON *)asked acceptedAs:(const char *)class with:(const EHJSON *)effective error:(NSError **)error {
    const EHJSON *names = EHAcceptNames(_state);
    const char *partition = EHJSONString(EHJSONMember(effective, Partition)), *kind = EHJSONString(EHJSONMember(asked, "kind"));
    NSDictionary *preferences = partition ? objectOf(effective) : nil;
    if (preferences && isHeldBack(_state, partition, class)) {
        EHJSON *held = EHJSONParse("[\"partition\"]", strlen("[\"partition\"]"), 0, NULL, 0);
        if (held) [self write:(EHEvent){.kind = "configuration-refused", .reason = "no-class"} creation:@(kind) class:nil preferences:held];
        EHJSONFree(held);
        refuse(error, HeldBack, NULL);
        return nil;
    }
    EHAcceptedCreation *accepted = [[[EHAcceptedCreation alloc] init] autorelease];
    accepted->_preferences = [preferences retain];
    accepted->_kind = [@(kind) copy];
    accepted->_class = [@(class) copy];
    accepted->_unrecorded = copyOf(names);
    accepted->_asked = copyOf(asked);
    if (preferences && accepted->_unrecorded && accepted->_asked) return accepted;
    refuse(error, [NSString stringWithFormat:@"This %s can't be made now", kind], "its preferences can't be read, or there is no memory for them");
    return nil;
}

- (void)refuseCreation:(const EHJSON *)asked why:(const char *)why error:(NSError **)error {
    EHJSON *explained = EHAcceptExplain(_state, asked, NULL, 0);
    const EHJSON *names = EHAcceptNames(_state);
    if (explained && names && (EHJSONCount(names) || !isMemory(why))) {
        const char *kind = EHJSONString(EHJSONMember(asked, "kind")), *reason = reasonOf(names, explained);
        [self write:(EHEvent){.kind = "configuration-refused", .reason = reason} creation:@(kind) class:nil preferences:names];
        refuse(error, descriptionOf(kind, reason, names), why);
    } else refuse(error, @"This window or view can't be read", why);
    EHJSONFree(explained);
}

// ASKED has another value in place of each that isn't JSON. It is refused all the same where no class looks at them, but then
// none of the schema's reasons is true.
- (void)refuseCreation:(const EHJSON *)asked without:(NSDictionary *)uncarried error:(NSError **)error {
    EHJSON *explained = EHAcceptExplain(_state, asked, NULL, 0);
    const EHJSON *names = EHJSONMember(explained, "names");
    const char *kind = explained ? EHJSONString(EHJSONMember(asked, "kind")) : "window or view";
    const char *reason = explained ? reasonOf(names, explained) : "not-recorded";
    if (strcmp(reason, "not-recorded"))     // that is what is left where a class takes it, and it wasn't looked up
        [self write:(EHEvent){.kind = "configuration-refused", .reason = reason} creation:@(kind) class:nil preferences:names];
    refuse(error, [NSString stringWithFormat:BecauseOf, kind, namesOf(uncarried)], "the app gave a value that isn't JSON");
    EHJSONFree(explained);
}

- (EHAcceptedCreation *)acceptCreation:(NSDictionary *)creation error:(NSError **)error {
    if (!isHere(error)) return nil;
    NSMutableDictionary *uncarried = [NSMutableDictionary dictionary];
    NSDictionary *whole = wholeOf(creation, uncarried);
    EHJSON *asked = whole ? jsonOf(whole) : NULL, *effective = NULL;
    char why[WhySize] = "", class[EHMaxClassId + 1] = "";
    EHAcceptedCreation *accepted = nil;
    if (!asked) unreadable(error, @"This window or view");
    else if ([uncarried count]) [self refuseCreation:asked without:uncarried error:error];
    else if (EHAcceptCreation(_state, asked, class, &effective, why, sizeof why)) accepted = [self creation:asked acceptedAs:class with:effective error:error];
    else [self refuseCreation:asked why:why error:error];
    EHJSONFree(effective);
    EHJSONFree(asked);
    return accepted;
}

- (void)creationWasMade:(EHAcceptedCreation *)accepted {
    if (!isHere(NULL) || !accepted || accepted->_made) return;
    accepted->_made = YES;
    [self write:(EHEvent){.kind = "configuration-created"} creation:accepted->_kind class:accepted->_class preferences:NULL];
    if (EHJSONCount(accepted->_unrecorded)) [self write:(EHEvent){.kind = "unrecorded"} creation:nil class:nil preferences:accepted->_unrecorded];
}

- (BOOL)refuseRecord:(const char *)record description:(NSString *)description why:(const char *)why error:(NSError **)error {
    if (!isMemory(why)) [self write:(EHEvent){.kind = "record-refused", .record = record}];
    return refuse(error, description, why);
}

- (BOOL)failEntry:(const char *)entry description:(NSString *)description error:(NSError **)error {
    [self write:(EHEvent){.kind = "failure", .entry = entry, .failure = "error"}];
    return refuse(error, description, NULL);
}

- (BOOL)acceptUse:(NSString *)name item:(id)item error:(NSError **)error {
    if (!isHere(error)) return NO;
    const char *use = textOf(name);
    EHJSON *json = item ? jsonOf(item) : NULL;
    char why[WhySize] = "";
    // session preloads have a method of their own, which looks at the script too
    BOOL known = use && strcmp(use, SessionPreloads) && (!item || json);
    BOOL accepted = known && EHAcceptAppUse(_state, use, json, why, sizeof why);
    EHJSONFree(json);
    if (accepted) return YES;
    if (known && !strcmp(use, "remote_package"))
        return [self refuseRecord:"remote_package" description:@"@electron/remote wasn't found when the app was converted" why:why error:error];
    if (known && !strcmp(use, "scheme_privileges") && textOf(item))
        return [self refuseRecord:"scheme_privileges" description:[NSString stringWithFormat:
            @"A scheme with these privileges wasn't found when the app was converted: %@", item] why:why error:error];
    return unreadable(error, @"What the app is about to use");
}

- (BOOL)acceptSessionPreload:(NSString *)path type:(NSString *)type error:(NSError **)error {
    if (!isHere(error)) return NO;
    const char *file = textOf(path), *kind = textOf(type);
    char why[WhySize] = "";
    if (!file || file[0] != '/' || (type && !kind)) return unreadable(error, @"A session's preload script, which needs an absolute path,");
    if (kind && !strcmp(kind, "service-worker"))
        return [self failEntry:"cap:service-worker-preload" description:@"A session's preload script of type service-worker isn't available in this converted app" error:error];
    EHJSON *json = type ? jsonOf(type) : NULL;
    BOOL accepted = (!type || json) && EHAcceptAppUse(_state, SessionPreloads, json, why, sizeof why);
    EHJSONFree(json);
    if (!accepted) return [self refuseRecord:SessionPreloads description:@"A preload script for a session wasn't found when the app was converted" why:why error:error];
    [self noteIfOutside:path];
    return YES;
}

// One line for each path. One that is only missing has none
- (void)noteIfOutside:(NSString *)path {
    if ([_outside containsObject:path] || isInside(_start->resources, textOf(path))) return;
    [_outside addObject:[[path copy] autorelease]];
    [self write:(EHEvent){.kind = "outside-preload"}];
}

- (void)preloadHasChanged:(NSString *)path { if (isHere(NULL) && textOf(path)) [self noteIfOutside:path]; }

- (BOOL)acceptPartition:(NSString *)partition error:(NSError **)error {
    if (!isHere(error)) return NO;
    const char *name = textOf(partition);
    if (!name) return unreadable(error, @"The partition's name");
    return !isHeldBack(_state, name, NULL) || [self failEntry:"cap:partition-persist" description:HeldBack error:error];
}

- (BOOL)acceptSessionPathWithError:(NSError **)error {
    return isHere(error) && [self failEntry:"api:session.fromPath" description:@"session.fromPath isn't available in this converted app" error:error];
}

- (BOOL)acceptSwitch:(NSString *)name value:(NSString *)value error:(NSError **)error {
    if (!isHere(error)) return NO;
    const char *text = textOf(name), *with = textOf(value);
    char why[WhySize] = "";
    if (!text || (value && !with)) return unreadable(error, @"A command-line switch");
    return EHAcceptSwitch(_state, text, with, why, sizeof why) ||
           [self refuseRecord:Switches description:[NSString stringWithFormat:@"The command-line switch %@ isn't available in this converted app", name] why:why error:error];
}

- (BOOL)acceptArgument:(NSString *)argument error:(NSError **)error {
    if (!isHere(error)) return NO;
    const char *text = textOf(argument);
    char why[WhySize] = "";
    if (!text) return unreadable(error, @"A command-line argument");
    return EHAcceptArgument(_state, text, why, sizeof why) ||
           [self refuseRecord:Switches description:[NSString stringWithFormat:@"The command-line argument %@ isn't available in this converted app", argument] why:why error:error];
}

- (void)note:(NSString *)kind fields:(NSDictionary *)fields {
    if (!isHere(NULL)) return;
    static const char *const kinds[] = {"entry-used", "late-message-refused", "sync-unanswered"};
    EHEvent event = {.count = [fields[@"count"] integerValue]};
    for (size_t i = 0; i < sizeof kinds / sizeof *kinds; i++) if ([kind isEqual:@(kinds[i])]) event.kind = kinds[i];
    if (!event.kind) return;
    if ([kind isEqual:@"entry-used"]) {
        const EHContent *content = EHContentBuiltIn();
        const char *asked = textOf(fields[@"entry"]);
        const EHJSON *entry = asked ? EHContentEntry(content, asked) : NULL;
        if (!entry) return;
        event.entry = EHJSONString(EHJSONMember(entry, "id"));
        event.status = EHContentStatus(content, event.entry, EHReceiptVersion(_start->receipt));
        if (event.status && !strcmp(event.status, "full")) return;
    }
    const EHRun *run = &_start->run;
    NSString *message = fields[@"message"], *origin = fields[@"origin"];
    dispatch_group_async(_lines, _writer, ^{
        @autoreleasepool {
            EHEvent line = event;
            line.message = [message UTF8String];
            line.origin = [origin UTF8String];
            EHObserveEvent(run, &line);
        }
    });
}

- (void)finishObservations { dispatch_group_wait(_lines, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(SecondsToFinish * NSEC_PER_SEC))); }

@end
