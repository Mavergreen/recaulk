#import "EHEnvironment.h"
#include <string.h>

extern char **environ;
static NSDictionary *gSwitches;

static BOOL isOurs(const char *entry, size_t name) {
#ifdef EH_TEST_HOST
    static const char *const names[] = {"RECAULK_ENGINE", "RECAULK_ENGINE_DEFER"};
    for (size_t i = 0; i < sizeof names / sizeof *names; i++) if (strlen(names[i]) == name && !strncmp(entry, names[i], name)) return YES;
#endif
    return !strncmp(entry, "EH_", 3);
}

// By entry, not by unsetenv: that leaves one without an equals sign.
NSDictionary *EHTakeEnvironment(void) {
    NSMutableDictionary *taken = [NSMutableDictionary dictionary];
    char **kept = environ;
    for (char **entry = environ; entry && *entry; entry++) {
        size_t length = strcspn(*entry, "=");
        if (!isOurs(*entry, length)) {
            *kept++ = *entry;
            continue;
        }
        NSString *name = [[[NSString alloc] initWithBytes:*entry length:length encoding:NSUTF8StringEncoding] autorelease];
        NSString *value = (*entry)[length] ? [NSString stringWithUTF8String:*entry + length + 1] : nil;
        if (name && value && !taken[name]) taken[name] = value;     // of two with one name, getenv gives the first
    }
    if (kept) *kept = NULL;
    return taken;
}

NSDictionary *EHKeptEnvironment(void) {
    NSMutableDictionary *kept = [NSMutableDictionary dictionary];
    for (char **entry = environ; entry && *entry; entry++) {
        const char *equals = strchr(*entry, '=');
        NSString *name = equals ? [[[NSString alloc] initWithBytes:*entry length:equals - *entry encoding:NSUTF8StringEncoding] autorelease] : nil;
        NSString *value = equals ? [NSString stringWithUTF8String:equals + 1] : nil;
        if ([name length] && value && !kept[name]) kept[name] = value;
    }
    return kept;
}

const char *EHSwitch(const char *name) { return [gSwitches[@(name)] UTF8String]; }

void EHSetSwitches(NSDictionary *switches) {
    [gSwitches release];
    gSwitches = [switches copy];
}
