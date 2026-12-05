/* mkostemps (10.12+) creates a temporary file with a suffix and open flags. */
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int mkostemps(char *path, int suffix_length, int flags)
{
    const int allowed_flags = O_APPEND | O_SHLOCK | O_EXLOCK | O_CLOEXEC;
    size_t length = strnlen(path, PATH_MAX);
    if (length == PATH_MAX) {
        errno = ENAMETOOLONG;
        return -1;
    }
    if (suffix_length < 0 || (size_t)suffix_length >= length ||
        (flags & ~allowed_flags) != 0) {
        errno = EINVAL;
        return -1;
    }

    char *suffix = path + length - suffix_length;
    char *first = suffix;
    while (first > path && first[-1] == 'X')
        --first;
    if (first == suffix || strchr(suffix, '/') != NULL) {
        errno = EINVAL;
        return -1;
    }

    static const char alphabet[] = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
    char starting_name[PATH_MAX];
    for (char *p = first; p != suffix; ++p)
        *p = alphabet[arc4random_uniform(sizeof(alphabet) - 1)];
    memcpy(starting_name, first, suffix - first);

    /* Start at a random name, then visit each candidate at most once. */
    do {
        int fd = open(path, O_RDWR | O_CREAT | O_EXCL | flags, 0600);
        if (fd >= 0 || errno != EEXIST)
            return fd;

        for (char *p = suffix; p != first;) {
            --p;
            char next = strchr(alphabet, *p)[1];
            *p = next ? next : alphabet[0];
            if (next)
                break;
        }
    } while (memcmp(starting_name, first, suffix - first) != 0);

    return -1;
}
