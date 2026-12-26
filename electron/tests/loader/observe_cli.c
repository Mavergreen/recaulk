// spec: electron/runtime/loader/EHObserve.h -- one JSON request a line on standard input, one number a line on standard output
//   usage: observe_cli               requests
//          observe_cli ID COUNT      tries until COUNT lines are written, and says how many tries failed
#define _DEFAULT_SOURCE
#include "EHObserve.h"
#include "EHShape.h"

extern const EHSchema EHObservationSchema;

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>

// EHObserve.c is built with this for write. LEFT is what the disk still takes; then it is full, -1: never
static long long left = -1;
static int calls;
ssize_t eh_test_write(int f, const void *bytes, size_t n);
ssize_t eh_test_write(int f, const void *bytes, size_t n) {
    calls++;
    if (left < 0) return write(f, bytes, n);
    if (!left) return errno = ENOSPC, -1;
    if (n > (size_t)left) n = (size_t)left;
    left -= (long long)n;
    return write(f, bytes, n);
}

static const char *text(const EHJSON *request, const char *name) { return EHJSONString(EHJSONMember(request, name)); }

static EHRun runOf(const EHJSON *r) {
    return (EHRun){text(r, "id"), text(r, "receipt"), text(r, "build"), text(r, "webkit"), text(r, "node"),
                   EHJSONInteger(EHJSONMember(r, "modules")), EHJSONIs(EHJSONMember(r, "mip"), 1) ? 1 : EHJSONIs(EHJSONMember(r, "mip"), 0) ? 0 : -1};
}

static int answer(const EHJSON *r) {
    const char *op = text(r, "op");
    const EHJSON *e = EHJSONMember(r, "event");
    if (!strcmp(op, "fits")) return EHShapeIs(&EHObservationSchema, EHJSONMember(r, "line"), EHContentBuiltIn(), NULL, 0);
    if (!strcmp(op, "observe")) return EHObserve(text(r, "id"), EHJSONMember(r, "line"));
    if (!strcmp(op, "room")) return left = EHJSONInteger(EHJSONMember(r, "bytes")), 0;
    if (!strcmp(op, "writes")) return calls;
    if (strcmp(op, "event")) exit(3);
    EHRun run = runOf(r);
    EHEvent event = {text(e, "kind"), text(e, "creation"), text(e, "class"), text(e, "reason"), text(e, "attribute"), text(e, "record"),
                     text(e, "requirement"), text(e, "entry"), text(e, "status"), text(e, "before"), text(e, "now"), text(e, "failure"), text(e, "origin"), text(e, "message"), text(e, "mode"), text(e, "cxx_runtime"),
                     EHJSONInteger(EHJSONMember(e, "count")), EHJSONMember(e, "preferences"),
                     EHJSONIs(EHJSONMember(e, "refused"), 1), EHJSONIs(EHJSONMember(e, "snapshot"), 1),
                     EHJSONIs(EHJSONMember(e, "node_major_differs"), 1)};
    return EHObserveEvent(&run, &event);
}

int main(int argc, char **argv) {
    if (argc == 3) {
        char digest[65];
        int written = 0, failed = 0;
        memset(digest, 'a', 64);
        digest[64] = 0;
        EHRun run = {.bundleId = argv[1], .receipt = digest, .build = "1", .modules = 0, .mip = -1};
        while (written < atoi(argv[2])) {
            if (!EHObserveEvent(&run, &(EHEvent){.kind = "sync-unanswered", .count = getpid(), .origin = "file"})) written++;
            else if (++failed == 60000) return 4;
            else usleep(1000);
        }
        printf("%d\n", failed);
        return 0;
    }
    char *line = NULL;
    size_t room = 0;
    for (ssize_t n; (n = getline(&line, &room, stdin)) > 0;) {
        EHJSON *r = EHJSONParse(line, (size_t)n, 0, NULL, 0);
        if (!r) exit(3);
        printf("%d\n", answer(r));
        fflush(stdout);
        EHJSONFree(r);
    }
    free(line);
    return 0;
}
