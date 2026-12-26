// platform: macOS-only -- dyld
// Stands in for the launcher: NAME.app/Contents/MacOS/PROGRAM calls the runtime beside NAME.app, as electron/launcher does
#include <dlfcn.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv, char **envp) {
    char program[PATH_MAX], path[PATH_MAX + 64], *slash;
    uint32_t size = sizeof program;
    int (*run)(int, char **, char **) = NULL;
    void *runtime;
    if (_NSGetExecutablePath(program, &size) != 0 || !realpath(program, path)) return 70;
    for (int up = 0; up < 4; up++) {
        if (!(slash = strrchr(path, '/'))) return 70;
        *slash = '\0';
    }
    strcat(path, "/recaulk-electron/runtime.dylib");
    runtime = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (runtime) *(void **)&run = dlsym(runtime, "recaulk_electron_main");
    if (run) return run(argc, argv, envp);
    fprintf(stderr, "launcher: %s\n", dlerror());
    return 70;
}
