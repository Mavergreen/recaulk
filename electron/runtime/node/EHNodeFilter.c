// What may reach Node from outside: Electron's rules for a packaged app and for ELECTRON_RUN_AS_NODE, and OpenSSL's variables,
// which Electron's own build never reads. Plain C without Node's headers, so that the loader can hold it.
#include "EHNodeHost.h"
#include <libproc.h>
#include <limits.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// The part of a word before "=" is name.
static bool named(const char *word, const char *name) {
    size_t n = strlen(name);
    return strncmp(word, name, n) == 0 && (word[n] == '\0' || word[n] == '=');
}
static bool anyNamed(const char *word, const char *const *names) {
    for (; *names; names++) if (named(word, *names)) return true;
    return false;
}

// platform: setenv changes only the first of two entries of one name, and a child may read the last
static void replace(const char *name, const char *value) {
    unsetenv(name);
    if (*value) setenv(name, value, 1);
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
    replace("NODE_OPTIONS", kept);
    if (*dropped) {
        for (char *c = dropped; *c; c++) if ((unsigned char)*c < ' ' || *c == 0x7f) *c = '?';
        fprintf(stderr, "NODE_OPTIONS: an app ignores %s\n", dropped);
    }
    free(words);
    free(kept);
    free(dropped);
}

static bool programOf(pid_t pid, char real[PATH_MAX]) {
    char path[PROC_PIDPATHINFO_MAXSIZE];
    return proc_pidpath(pid, path, sizeof path) > 0 && realpath(path, real);
}
// Weaker than Electron, which compares code signatures: a program that forks and then execs the app passes. It could as well
// have passed -r.
static bool parentIsThisProgram(void) {
    char parent[PATH_MAX], self[PATH_MAX];
    return programOf(getppid(), parent) && programOf(getpid(), self) && strcmp(parent, self) == 0;
}

#pragma mark - The runtime's own leavings

// The runtime put Contents/Resources/libobjcShim.dylib and preload/*.dylib of the converted app into its child, whose
// children inherited them.
static bool wasInserted(const char *path) {
    static const char resources[] = ".app/Contents/Resources/", preload[] = "preload/", dylib[] = ".dylib";
    const char *inside = NULL;
    for (const char *at = path; (at = strstr(at, resources)); at++) inside = at + sizeof resources - 1;
    if (!inside) return false;
    if (strcmp(inside, "libobjcShim.dylib") == 0) return true;
    size_t length = strlen(inside);
    return strncmp(inside, preload, sizeof preload - 1) == 0 && !strchr(inside + sizeof preload - 1, '/')
        && length >= sizeof preload + sizeof dylib - 2 && strcmp(inside + length - (sizeof dylib - 1), dylib) == 0;
}
static void removeLeavings(void) {
    // By name: another EH_ variable is the user's.
    static const char *const own[] = {"EH_APP_NAME", "EH_APP_PATH", "EH_APP_VERSION", "EH_BUNDLE_PATH", "EH_DEFAULT_UA",
                                      "EH_IPC_FD", "EH_RESOURCE_PATH", NULL};
    for (const char *const *name = own; *name; name++) unsetenv(*name);

    const char *value = getenv("DYLD_INSERT_LIBRARIES");
    if (!value) return;
    size_t size = strlen(value) + 1;
    char *paths = strdup(value), *kept = calloc(1, size);
    if (!paths || !kept) abort();
    bool removed = false, any = false;
    for (char *rest = paths, *path; (path = strsep(&rest, ":")); ) {
        if (wasInserted(path)) { removed = true; continue; }
        if (any) strlcat(kept, ":", size);
        strlcat(kept, path, size);
        any = true;
    }
    if (removed) replace("DYLD_INSERT_LIBRARIES", kept);
    free(paths);
    free(kept);
}

#pragma mark -

static void setAside(EHNodeKept *kept, int index, const char *name, bool take) {
    kept->variables[index].name = name;
    kept->variables[index].value = NULL;
    const char *value = getenv(name);
    if (!take || !value) return;
    if (!(kept->variables[index].value = strdup(value))) abort();
    unsetenv(name);
}
static void ignore(const char *name) {
    if (!getenv(name)) return;
    fprintf(stderr, "%s: this app ignores it\n", name);
    unsetenv(name);
}

int EHNodeFilterEnvironment(int mode, unsigned flags, EHNodeKept *kept, char **error) {
    static bool filtered;
    if (filtered || (mode != EHNodeFilterApp && mode != EHNodeFilterNode)) {
        if (error) *error = strdup(filtered ? "the environment was filtered already" : "no such mode of the environment's filter");
        return -1;
    }
    filtered = true;
    const bool app = mode == EHNodeFilterApp;
    removeLeavings();
    if (app) {
        if (flags & EHNodeOptionsVariable) filterOptions();
        else {
            ignore("NODE_OPTIONS");
            ignore("NODE_EXTRA_CA_CERTS");
            ignore("NODE_REPL_EXTERNAL_MODULE");   // Node refuses to start when it finds this and may not read the first
        }
    } else {
        if (!(flags & EHNodeOptionsVariable)) {
            unsetenv("NODE_OPTIONS");
            unsetenv("NODE_EXTRA_CA_CERTS");
        }
        if ((getenv("NODE_OPTIONS") || getenv("NODE_REPL_EXTERNAL_MODULE")) && !parentIsThisProgram()) {
            unsetenv("NODE_OPTIONS");
            unsetenv("NODE_REPL_EXTERNAL_MODULE");
            fprintf(stderr, "NODE_OPTIONS and NODE_REPL_EXTERNAL_MODULE are ignored, because another program started this one\n");
        }
    }
    // Node reads OPENSSL_CONF as it starts. OpenSSL reads the certificates' two at each thread's first use of TLS, and the
    // directories, which hold code, when something asks for a provider or an engine by name. Whoever can set those four for
    // run-as-Node can also pass it -r.
    static const char *const aside[EHNodeKeptCount] = {"OPENSSL_CONF", "OPENSSL_MODULES", "OPENSSL_ENGINES",
                                                       "SSL_CERT_FILE", "SSL_CERT_DIR"};
    for (int i = 0; i < EHNodeKeptCount; i++) setAside(kept, i, aside[i], app || i == 0);
    // With no inspector to take it, the signal's default action would end the app. In run-as-Node, Node blocks it itself.
    if (app && !(flags & EHNodeInspect)) {
        sigset_t signals;
        sigemptyset(&signals);
        sigaddset(&signals, SIGUSR1);
        pthread_sigmask(SIG_BLOCK, &signals, NULL);
    }
    kept->mode = mode;
    kept->flags = flags;
    return 0;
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
        if (anyNamed(argv[i], always) || ((flags & EHNodeInspect) && anyNamed(argv[i], inspect))) out[count++] = argv[i];
    return count;
}
