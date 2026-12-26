// platform: macOS-only
// spec: verify.py "THE LOG FORMAT", n6 -- a child's own list of its open descriptors, by asking about each number
//   usage: fds OUT    writes them to OUT as a JSON list
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>

int main(int argc, char **argv) {
    static int open_ones[65536];
    int most = getdtablesize(), count = 0, fd, i;
    FILE *out;
    if (argc != 2) return 2;
    for (fd = 0; fd < most && count < 65536; fd++)
        if (fcntl(fd, F_GETFD) != -1) open_ones[count++] = fd;
    if (!(out = fopen(argv[1], "w"))) return 1;
    for (i = 0; i < count; i++) fprintf(out, "%s%d", i ? ", " : "[", open_ones[i]);
    fprintf(out, "%s]\n", count ? "" : "[");
    return fclose(out) != 0;
}
