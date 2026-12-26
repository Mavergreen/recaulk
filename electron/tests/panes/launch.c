// spec: build/build-electron-panes.sh -- the main executable of the pane probes, linked as the converted apps' launcher
//       is (10.9 SDK, no default config), because WebKit's SDK-gated behaviours follow the SDK of the main executable.
//       Like the launcher it holds no AppKit or WebKit: it loads panes.dylib from beside itself and calls into it.
#include <dlfcn.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    char path[PATH_MAX];
    uint32_t size = sizeof path;
    if (_NSGetExecutablePath(path, &size) != 0) return 3;
    char *slash = strrchr(path, '/');
    if (!slash || (size_t)(slash - path) + sizeof "/panes.dylib" > sizeof path) return 3;
    memcpy(slash, "/panes.dylib", sizeof "/panes.dylib");
    void *core = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!core) {
        fprintf(stderr, "panes: %s\n", dlerror());
        return 3;
    }
    int (*run)(int, char **);
    *(void **)&run = dlsym(core, "pane_main");
    return run ? run(argc, argv) : 3;
}
