// spec: electron/runtime/loader/EHAddon.h -- does what the core would, for the bundle of RESOURCES, whose receipt is on stdin
//   usage: addon_cli RESOURCES entry | payload PATH | open PATH... | ask PATH... | bare PATH | compare PATH...
// `ask` opens no addon, and `bare` opens one with nothing asked. `compare` is by EHImage.h alone.
// For each PATH of `open` it says "opened", "failed" with dyld's reason, or "refused" with ours, which alone is an observation.
#include "EHAddon.h"
#include "EHDisk.h"
#include "EHImage.h"

#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// so that a fault here leaves no crash report, and the test still fails
static void fault(int number) { (void)number; _exit(70); }

static void script(const char *path) {
    FILE *f = fopen(path, "r");
    char text[200] = "";
    if (f && !fgets(text, sizeof text, f)) text[0] = 0;
    if (f) fclose(f);
    printf("%s\n", text);
}

static int isLast(const char *path) {
    const char *slash = strrchr(path, '/');
    return !strcmp(slash ? slash + 1 : path, "last.dylib");
}

static int find(void *image, const char *name) {
    char real[PATH_MAX];
    if (!isLast(name)) return 0;
    printf("%s\n", EHImageFind(image, name, real) ? real : "none");
    return 1;
}

// The last.dylib that the library at PATH leads to by EHImage.h, and the one that dyld loads for it
static void compare(const char *path) {
    char real[PATH_MAX];
    EHImage image = {EHImageRead(path, NULL, 0), path};
    if (!image.header || !EHImageEach(&image, EHImageLoads, find, &image)) printf("it loads none\n");
    free((void *)(uintptr_t)image.header);
    const char *theirs = "none";
    if (dlopen(path, RTLD_NOW | RTLD_LOCAL))
        for (uint32_t i = 0; i < _dyld_image_count(); i++)
            if (isLast(_dyld_get_image_name(i)) && realpath(_dyld_get_image_name(i), real)) theirs = real;
    printf("%s\n", theirs);
}

int main(int argc, char **argv) {
    static char text[1 << 20];
    char why[1000] = "", payload[PATH_MAX], file[PATH_MAX];
    signal(SIGSEGV, fault);
    signal(SIGBUS, fault);
    signal(SIGILL, fault);
    if (argc < 3) return 2;
    size_t n = fread(text, 1, sizeof text, stdin);
    EHReceipt *receipt = EHReceiptRead(text, n, EHContentBuiltIn(), why, sizeof why);
    if (!receipt) { fprintf(stderr, "%s\n", why); return 3; }
    if (!strcmp(argv[2], "entry")) {
        int ok = EHEntry(receipt, argv[1], payload, file, why, sizeof why);
        printf("%d\n%s\n%s\n%s\n", ok, why, payload, file);
        if (ok) script(file);
    }
    for (int i = 3; i < argc; i++) {
        if (!strcmp(argv[2], "payload")) printf("%s\n", EHPayloadPath(argv[1], argv[i], file, sizeof file) ? file : "none");
        else if (!strcmp(argv[2], "compare")) compare(argv[i]);
        else {
            const char *requirement = NULL;
            EHAddonAnswer answer = !strcmp(argv[2], "bare") ? EHAddonReady : EHAddonPrepare(receipt, argv[1], argv[i], &requirement, why, sizeof why);
            if ((answer == EHAddonRefused) != (requirement != NULL)) return 4;
            const char *said = "refused ";
            if (answer != EHAddonRefused && !strcmp(argv[2], "ask")) said = "may open";
            else if (answer != EHAddonRefused) {
                // as Node opens an addon
                int open = dlopen(argv[i], RTLD_NOW | RTLD_LOCAL) != NULL;
                said = open ? answer == EHAddonNodeFails ? "let through " : "opened" : "failed ";
                snprintf(why, sizeof why, "%s", open ? "" : dlerror());
            }
            for (char *p = why; *p; p++) if (*p == '\n') *p = ' ';
            printf("%s%s%s%s\n", said, requirement ? requirement : "", requirement ? ": " : "", why);
        }
    }
    EHReceiptFree(receipt);
    return 0;
}
