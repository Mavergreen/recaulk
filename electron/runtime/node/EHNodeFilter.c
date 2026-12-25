// What may reach the app's Node from outside: Electron's rules for a packaged app, and three variables of OpenSSL's that
// Electron's own build never reads. Plain C without Node's headers, so that the loader can hold it.
#include "EHNodeHost.h"
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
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

#pragma mark - NODE_OPTIONS

// Node drops double quotes, and lets them and backslashes hold a space: a word with an open quote would swallow the next.
static bool quotesClosed(const char *word) {
    bool open = false;
    for (; *word; word++) {
        if (*word == '\\') return false;
        if (*word == '"') open = !open;
    }
    return !open;
}

static void filterOptions(void) {
    static const char *const allowed[] = {"--http-parser", "--max-http-header-size", NULL};
    const char *value = getenv("NODE_OPTIONS");
    if (!value) return;
    size_t size = strlen(value) + 1;
    char *words = strdup(value), *kept = calloc(1, size), *dropped = calloc(1, size + 1);
    if (!words || !kept || !dropped) abort();
    for (char *rest = words, *word; (word = strsep(&rest, " ")); ) {
        if (!*word) continue;
        char *list = anyNamed(word, allowed) && quotesClosed(word) ? kept : dropped;
        if (*list) strlcat(list, " ", size);
        strlcat(list, word, size);
    }
    if (*kept) setenv("NODE_OPTIONS", kept, 1);
    else unsetenv("NODE_OPTIONS");
    if (*dropped) {
        for (char *c = dropped; *c; c++) if ((unsigned char)*c < ' ' || *c == 0x7f) *c = '?';
        fprintf(stderr, "NODE_OPTIONS: an app ignores %s\n", dropped);
    }
    free(words);
    free(kept);
    free(dropped);
}

#pragma mark - Variables set aside

// Node reads OPENSSL_CONF as it starts, and OpenSSL the other two at each thread's first use of TLS. The values wait in the
// environment under these names, because the image that takes them may not be the one that filtered.
static const char *const gAside[][2] = {
    {"OPENSSL_CONF", "EH_KEPT_OPENSSL_CONF"},
    {"SSL_CERT_FILE", "EH_KEPT_SSL_CERT_FILE"},
    {"SSL_CERT_DIR", "EH_KEPT_SSL_CERT_DIR"},
};
enum { kAside = sizeof gAside / sizeof *gAside };

const char *EHNodeFilterKept(const char *name) {
    static bool taken;
    static char *kept[kAside];
    for (int i = 0; !taken && i < kAside; i++) {
        const char *value = getenv(gAside[i][1]);
        if (!value) continue;
        if (!(kept[i] = strdup(value))) abort();
        unsetenv(gAside[i][1]);
    }
    taken = true;
    for (int i = 0; i < kAside; i++) if (strcmp(name, gAside[i][0]) == 0) return kept[i];
    return NULL;
}

#pragma mark -

void EHNodeFilterEnvironment(unsigned flags) {
    if (flags & EHNodeOptionsVariable) filterOptions();
    else {
        // Node refuses to start when it is told to ignore NODE_OPTIONS and finds the third.
        static const char *const refused[] = {"NODE_OPTIONS", "NODE_EXTRA_CA_CERTS", "NODE_REPL_EXTERNAL_MODULE"};
        for (int i = 0; i < 3; i++) {
            if (!getenv(refused[i])) continue;
            fprintf(stderr, "%s: this app ignores it\n", refused[i]);
            unsetenv(refused[i]);
        }
    }
    // The runtime's own settings, when Node was a child. By name: another EH_ variable is the user's.
    static const char *const own[] = {"EH_APP_NAME", "EH_APP_PATH", "EH_APP_VERSION", "EH_BUNDLE_PATH", "EH_DEFAULT_UA",
                                      "EH_IPC_FD", "EH_RESOURCE_PATH", NULL};
    for (const char *const *name = own; *name; name++) unsetenv(*name);
    for (int i = 0; i < kAside; i++) {
        const char *value = getenv(gAside[i][0]);
        if (value) setenv(gAside[i][1], value, 1);
        else unsetenv(gAside[i][1]);   // whoever started the app may have set it
        unsetenv(gAside[i][0]);
    }
    // With no inspector to take it, the signal's default action would end the app.
    if (!(flags & EHNodeInspect)) {
        sigset_t signals;
        sigemptyset(&signals);
        sigaddset(&signals, SIGUSR1);
        pthread_sigmask(SIG_BLOCK, &signals, NULL);
    }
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
    for (int i = 0; i < argc; i++)
        if (i == 0 || anyNamed(argv[i], always) || ((flags & EHNodeInspect) && anyNamed(argv[i], inspect)))
            out[count++] = argv[i];
    return count;
}
