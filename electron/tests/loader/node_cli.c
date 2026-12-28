// spec: electron/runtime/loader/EHNodeFacts.h, EHImage.h -- prints what each says of the files of a prefix, or of one library
//   usage: node_cli installed PREFIX | loads FILE...
#include "EHImage.h"
#include "EHNodeFacts.h"

#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// so that a fault here leaves no crash report, and the test still fails
static void fault(int number) { (void)number; _exit(70); }

static int say(void *context, const char *name) {
    (void)context;
    putchar(' ');
    for (; *name; name++) putchar(*name > ' ' && *name < 0x7f ? *name : '?');
    return 0;
}

int main(int argc, char **argv) {
    char why[1000] = "";
    signal(SIGSEGV, fault);
    signal(SIGBUS, fault);
    signal(SIGILL, fault);
    if (argc == 3 && !strcmp(argv[1], "installed")) {
        EHNodeInstalled node;
        int whole = EHNodeInstalledRead(argv[2], &node, why, sizeof why);
        printf("%d\n%s\n%zu\n%s\n%s\n%s\n%s\n%lld %lld\n", whole, why, node.length, node.product, node.version, node.facts.libnode,
               node.facts.version, (long long)node.facts.modules, (long long)node.facts.napi);
        if (node.embedding && strlen(node.embedding) != node.length) return 5;
        free(node.embedding);
        return 0;
    }
    if (argc < 3 || strcmp(argv[1], "loads")) return 2;
    for (int i = 2; i < argc; i++) {
        struct mach_header_64 *header = EHImageRead(argv[i], why, sizeof why);
        EHImage image = {header, argv[i]};
        printf("%d", header != NULL);
        if (header) EHImageEach(&image, EHImageLoads, say, NULL);
        else printf(" %s", why);
        printf("\n");
        free(header);
    }
    return 0;
}
