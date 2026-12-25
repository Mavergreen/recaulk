#ifndef RECAULK_RENAME_EXCL_H
#define RECAULK_RENAME_EXCL_H
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

/* platform: the build reaches MacPorts' sys/stdio.h, not Recaulk's, which defines these as the 11.3 SDK does */
#ifndef RENAME_EXCL
#define RENAME_EXCL 0x00000004
#endif

/* spec: README.md "Renaming without replacing" -- 10.9's kernel has no exclusive rename, so RENAME_EXCL is
   link then unlink: link's EEXIST is the no-replace guarantee, and for a moment both names exist. flags 0
   is renameat; every other flag, a directory or a symbolic link is ENOTSUP. */
static int recaulk_renameatx(int fromfd, const char *from, int tofd, const char *to, unsigned int flags) {
    struct stat before, after;
    int err;
    if (flags == 0) return renameat(fromfd, from, tofd, to);
    if (flags != RENAME_EXCL) { errno = ENOTSUP; return -1; }
    if (fstatat(fromfd, from, &before, AT_SYMLINK_NOFOLLOW) != 0) return -1;
    /* platform: xnu-2422's link(2) follows a symbolic link, and links a directory its owner names on a
       volume that allows directory hard links (HFS+), so neither can move by link and unlink. */
    if (S_ISDIR(before.st_mode) || S_ISLNK(before.st_mode)) { errno = ENOTSUP; return -1; }
    if (linkat(fromfd, from, tofd, to, 0) != 0) {
        /* platform: a volume without hard links (FAT, SMB, some FUSE) refuses link(2) with one of these. */
        if (errno == EPERM || errno == ENOTSUP || errno == EOPNOTSUPP) errno = ENOTSUP;
        return -1;
    }
    /* spec: README.md "Renaming without replacing" -- a name swapped for a symbolic link between the check
       and the link would have linked what it points to; that link is undone. */
    if (fstatat(tofd, to, &after, AT_SYMLINK_NOFOLLOW) != 0) return -1;
    if (after.st_dev != before.st_dev || after.st_ino != before.st_ino) {
        (void)unlinkat(tofd, to, 0);
        errno = ENOTSUP;
        return -1;
    }
    if (unlinkat(fromfd, from, 0) != 0) {
        err = errno;
        (void)unlinkat(tofd, to, 0);
        errno = err;
        return -1;
    }
    return 0;
}
#endif
