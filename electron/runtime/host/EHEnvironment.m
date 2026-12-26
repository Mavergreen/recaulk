#import "EHEnvironment.h"
#include <string.h>

extern char **environ;
static NSDictionary *gSwitches;

// By entry, not by unsetenv: that leaves one without an equals sign.
NSDictionary *EHTakeEnvironment(void) {
    NSMutableDictionary *taken = [NSMutableDictionary dictionary];
    char **kept = environ;
    for (char **entry = environ; entry && *entry; entry++) {
        size_t length = strcspn(*entry, "=");
        if (strncmp(*entry, "EH_", 3) && strncmp(*entry, "RECAULK_ENGINE_DEFER=", length + 1)) {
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

const char *EHSwitch(const char *name) { return [gSwitches[@(name)] UTF8String]; }

void EHSetSwitches(NSDictionary *switches) {
    [gSwitches release];
    gSwitches = [switches copy];
}
