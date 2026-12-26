// platform: macOS-only -- CommonCrypto; no Node in it, so it may be given any file at all
// spec: electron/runtime/node/EHNodeSnapshot.h -- whether a snapshot would reach Node, and if not, why
//   usage: node_snapshot BLOB RELEASE [OUT]    "accepted", with what Node would be given in OUT; or "refused: WHY"
#include "EHNodeSnapshot.h"

#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    char why[256] = "";
    size_t size = 0;
    if (argc < 3) return 64;
    char *data = EHNodeSnapshotRead(argv[1], argv[2], &size, why, sizeof why);
    if (!data) return printf("refused: %s\n", why) < 0;
    if (argc > 3) {
        FILE *out = fopen(argv[3], "w");
        if (!out || fwrite(data, 1, size, out) != size || fclose(out) != 0) return 1;
    }
    free(data);
    return puts("accepted") < 0;
}
