/* spec: electron/launcher/launcher.c -- a stand-in for the launcher: it opens the loader that the test names, and calls it */
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv, char **envp) {
    const char *shut = getenv("LOADER_TEST_CLOSED");
    void *image = dlopen(getenv("LOADER_TEST_RUNTIME"), RTLD_NOW | RTLD_LOCAL);
    int (*entry)(int, char **, char **) = image ? (int (*)(int, char **, char **))dlsym(image, "recaulk_electron_main") : NULL;
    if (!entry) return fprintf(stderr, "start: %s\n", dlerror()), 4;
    if (shut) for (int f = 0; f < 3; f++) close(f);
    return entry(argc, argv, envp);
}
