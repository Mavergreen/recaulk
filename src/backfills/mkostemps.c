/* mkostemps: create a unique file while retaining a caller-supplied suffix.
 * Use open with all flags in one operation: setting FD_CLOEXEC afterwards
 * would leak the descriptor if another thread forks and execs in between.
 * Flag contract: Apple's Libc stdio/FreeBSD/mktemp.c.
 */
#include <sys/param.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int mkostemps(char *path, int suffixlen, int flags) {
    static const char alphabet[] =
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
    size_t len = strlen(path), end, start, i;
    unsigned attempt;
    if (flags & ~(O_APPEND | O_SHLOCK | O_EXLOCK | O_CLOEXEC)) {
        errno = EINVAL;
        return -1;
    }
    if (suffixlen < 0 || (size_t)suffixlen >= len) {
        errno = EINVAL;
        return -1;
    }
    if (len >= MAXPATHLEN) {
        errno = ENAMETOOLONG;
        return -1;
    }
    end = len - (size_t)suffixlen;
    if (strchr(path + end, '/')) {
        errno = EINVAL;
        return -1;
    }
    start = end;
    while (start > 0 && path[start - 1] == 'X') --start;
    /* With no Xs, open still enforces exclusive creation of the literal path. */
    for (attempt = 0; attempt < 256; ++attempt) {
        int fd;
        for (i = start; i < end; ++i)
            path[i] = alphabet[arc4random_uniform(sizeof(alphabet) - 1)];
        fd = open(path, O_RDWR | O_CREAT | O_EXCL | flags, 0600);
        if (fd >= 0 || errno != EEXIST || start == end) return fd;
    }
    errno = EEXIST;
    return -1;
}
