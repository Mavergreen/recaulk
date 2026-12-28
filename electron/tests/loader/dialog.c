// spec: electron/runtime/loader/EHRefusal.h -- the test build's dialog: a line in a file, and nothing on a screen
#include "EHRefusal.h"

#include <stdio.h>
#include <stdlib.h>

void EHDialog(const char *message) {
    FILE *f = fopen(getenv("LOADER_TEST_DIALOG"), "a");
    if (!f) exit(3);
    fprintf(f, "%s\n", message);
    fclose(f);
}
