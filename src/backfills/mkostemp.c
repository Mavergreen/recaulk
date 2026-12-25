/*
 * mkostemp (10.12+) is mkostemps with no suffix: the same flags (O_APPEND, O_SHLOCK, O_EXLOCK, O_CLOEXEC), all
 * taken by the one open that creates the file.
 */
#include <stdlib.h>
#include <unistd.h>

int mkostemp(char *path, int flags)
{
    return mkostemps(path, 0, flags);
}
