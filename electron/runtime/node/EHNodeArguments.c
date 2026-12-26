// Which of the app's arguments Node may parse: Electron's list for a packaged app. Apart from EHNodeFilter.c, because the core
// needs this and must have no EHNodeFilterEnvironment.
#include "EHNodeFilter.h"
#include <stdbool.h>
#include <stddef.h>
#include <string.h>

// The part of a word before "=" is name.
static bool named(const char *word, const char *name) {
    size_t n = strlen(name);
    return strncmp(word, name, n) == 0 && (word[n] == '\0' || word[n] == '=');
}
static bool anyNamed(const char *word, const char *const *names) {
    for (; *names; names++) if (named(word, *names)) return true;
    return false;
}

int EHNodeFilterArguments(int argc, char **argv, unsigned flags, char **out) {
    static const char *const always[] = {
        "--", "--diagnostic-dir", "--dns-result-order", "--no-deprecation", "--throw-deprecation", "--trace-deprecation",
        "--trace-warnings", "--no-experimental-global-navigator", NULL};
    static const char *const inspect[] = {
        "--debug", "--debug-brk", "--debug-port", "--inspect", "--inspect-brk", "--inspect-brk-node", "--inspect-port",
        "--inspect-publish-uid", "--experimental-network-inspection", "--experimental-inspector-network-resource",
        "--experimental-transform-types", NULL};
    int count = 0;
    if (argc > 0) out[count++] = argv[0][0] == '-' ? (char *)"node" : argv[0];
    for (int i = 1; i < argc; i++)
        if (anyNamed(argv[i], always) || ((flags & EHFuseInspect) && anyNamed(argv[i], inspect))) out[count++] = argv[i];
    return count;
}
