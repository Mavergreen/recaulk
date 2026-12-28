#define _DEFAULT_SOURCE         // realpath, under -std=c11 on Linux
#include "EHDisk.h"

#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Whether PATH, a real one, is in the directory that PARENT/NAME leads to. Then OUT gets AS, a "/" and the rest.
// -1: it is, and there is no room.
static int isUnder(const char *parent, const char *name, const char *path, const char *as, char *out, size_t room) {
    char joined[PATH_MAX], real[PATH_MAX];
    int n = snprintf(joined, sizeof joined, "%s/%s", parent, name);
    if (n < 0 || (size_t)n >= sizeof joined || !realpath(joined, real)) return 0;
    size_t length = strlen(real);
    if (strncmp(path, real, length) || path[length] != '/') return 0;
    n = snprintf(out, room, "%s%s", as, path + length);
    if (n >= 0 && (size_t)n < room) return 1;
    out[0] = 0;
    return -1;
}

static int start(const char *resources, const char *path, char real[PATH_MAX], char *out, size_t room) {
    if (!out || !room) return 0;
    out[0] = 0;
    return resources && path && path[0] == '/' && realpath(path, real);
}

int EHPayloadPath(const char *resources, const char *path, char *out, size_t room) {
    static const char *const roots[] = {"app", "app.asar", "app.asar.unpacked"};
    char real[PATH_MAX];
    if (!start(resources, path, real, out, room)) return 0;
    int found = 0;
    for (int i = 0; i < 3 && !found; i++) found = isUnder(resources, roots[i], real, roots[i], out, room);
    return found > 0;
}

int EHBundlePath(const char *resources, const char *path, char *out, size_t room) {
    char real[PATH_MAX], contents[PATH_MAX];
    if (!start(resources, path, real, out, room)) return 0;
    // Resources may be a link, so Contents is what is left without it, and not its ".."
    const char *end = strrchr(resources, '/');
    if (!end || (size_t)(end - resources) >= sizeof contents) return 0;
    snprintf(contents, sizeof contents, "%.*s", (int)(end - resources), resources);
    int found = isUnder(resources, ".", real, "Contents/Resources", out, room);
    return (found ? found : isUnder(contents, ".", real, "Contents", out, room)) > 0;
}
