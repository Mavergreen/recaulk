// spec: electron/runtime/loader/EHAddon.h -- does what the core would, for the bundle of RESOURCES, whose receipt is on stdin
//   usage: addon_cli RESOURCES entry | payload PATH | open PATH... | bare PATH      `bare` opens it with nothing asked
#include "EHAddon.h"
#include "EHDisk.h"

#include <dlfcn.h>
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
        else {
            int ok = !strcmp(argv[2], "bare") || EHAddonPrepare(receipt, argv[1], argv[i], why, sizeof why);
            // as Node opens an addon
            if (ok) snprintf(why, sizeof why, "%s", dlopen(argv[i], RTLD_NOW | RTLD_LOCAL) ? "opened" : dlerror());
            for (char *p = why; *p; p++) if (*p == '\n') *p = ' ';
            printf("%s%s\n", ok ? "" : "refused ", why);
        }
    }
    EHReceiptFree(receipt);
    return 0;
}
