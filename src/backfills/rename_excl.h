#ifndef RECAULK_RENAME_EXCL_H
#define RECAULK_RENAME_EXCL_H
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

/* platform: the build reaches MacPorts' sys/stdio.h, not Recaulk's, which defines these as the 11.3 SDK does */
#ifndef RENAME_EXCL
#define RENAME_EXCL 0x00000004
#endif

static int recaulk_same_file(const struct stat *a, const struct stat *b) {
    return a->st_dev == b->st_dev && a->st_ino == b->st_ino;
}

/* spec: README.md "Renaming without replacing" -- an undo removes a name only while it still names the file
   this call linked there; otherwise it touches nothing, and both names can remain */
static void recaulk_rename_undo(int fd, const char *name, const struct stat *linked) {
    struct stat now;
    if (fstatat(fd, name, &now, AT_SYMLINK_NOFOLLOW) == 0 && recaulk_same_file(&now, linked))
        (void)unlinkat(fd, name, 0);
}

/* spec: README.md "Renaming without replacing" -- the two names lie in one directory, spelled alike: the same
   directory part and, unless that is absolute, the same descriptor */
static int recaulk_same_dir(int fromfd, const char *from, int tofd, const char *to) {
    const char *a = strrchr(from, '/'), *b = strrchr(to, '/');
    size_t la = a ? (size_t)(a - from) + 1 : 0, lb = b ? (size_t)(b - to) + 1 : 0;
    if (la != lb || memcmp(from, to, la) != 0) return 0;
    return from[0] == '/' || fromfd == tofd;
}

/* spec: README.md "Renaming without replacing" -- 10.9's kernel has no exclusive rename, so RENAME_EXCL is
   link then unlink: link's EEXIST is the no-replace guarantee, and for a moment both names exist. flags 0
   is renameat; every other flag, a directory or a symbolic link (but by its own entry) is ENOTSUP. */
static int recaulk_renameatx(int fromfd, const char *from, int tofd, const char *to, unsigned int flags) {
    struct stat before, dest, after;
    size_t n;
    int err;
    if (flags == 0) return renameat(fromfd, from, tofd, to);
    if (flags != RENAME_EXCL) { errno = ENOTSUP; return -1; }
    if (fstatat(fromfd, from, &before, AT_SYMLINK_NOFOLLOW) != 0) return -1;
    /* platform: a new name ending in a slash names a directory, which no link makes; 10.12's renamex_np
       answers EEXIST when one is there, else the lookup's error (ENOENT, ENOTDIR), and a link on 10.9
       could make a file the check after it cannot name */
    n = strlen(to);
    if (n > 0 && to[n - 1] == '/') {
        if (fstatat(tofd, to, &dest, 0) == 0) errno = EEXIST;
        return -1;
    }
    if (fstatat(tofd, to, &dest, AT_SYMLINK_NOFOLLOW) == 0) {
        /* spec: README.md "Renaming without replacing" -- the same file with one link, by both names in one
           directory, is one directory entry (the same path, or a rename of case or normalisation only), so
           renameat replaces nothing; with more links it may be another entry, where renameat would report a
           rename it did not make, and by two directories a directory between could change (window (d)) */
        if (recaulk_same_file(&dest, &before) && before.st_nlink == 1 && dest.st_nlink == 1
            && recaulk_same_dir(fromfd, from, tofd, to))
            return renameat(fromfd, from, tofd, to);
        errno = EEXIST;
        return -1;
    }
    /* platform: xnu-2422's link(2) follows a symbolic link, and links a directory its owner names on a
       volume that allows directory hard links (HFS+), so neither can move by link and unlink. */
    if (S_ISDIR(before.st_mode) || S_ISLNK(before.st_mode)) { errno = ENOTSUP; return -1; }
    /* platform: rename(2) refuses an immutable or append-only file with EPERM, as 10.12's renamex_np does */
    if (before.st_flags & (UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)) { errno = EPERM; return -1; }
    if (linkat(fromfd, from, tofd, to, 0) != 0) {
        /* platform: a volume without hard links (FAT, SMB, some FUSE) refuses link(2) with one of these. */
        if (errno == EPERM || errno == ENOTSUP || errno == EOPNOTSUPP) errno = ENOTSUP;
        return -1;
    }
    /* spec: README.md "Renaming without replacing" -- the link made a name this call cannot see: touch nothing */
    if (fstatat(tofd, to, &after, AT_SYMLINK_NOFOLLOW) != 0) return -1;
    /* spec: README.md "Renaming without replacing" -- another file at the new name: the old name became a
       symbolic link before the link, which followed it, or another process replaced the new name. Which of
       the two can't be told, and the second's file is not this call's: touch nothing */
    if (!recaulk_same_file(&after, &before)) { errno = ENOTSUP; return -1; }
    /* spec: README.md "Renaming without replacing" -- the old name is unlinked only while it still names the
       file now at the new name; replaced or gone, the file has moved and the old name is not this
       call's; any other failure to look leaves both names */
    if (fstatat(fromfd, from, &after, AT_SYMLINK_NOFOLLOW) != 0) return errno == ENOENT ? 0 : -1;
    if (!recaulk_same_file(&after, &before)) return 0;
    if (unlinkat(fromfd, from, 0) != 0) {
        err = errno;
        recaulk_rename_undo(tofd, to, &before);
        errno = err;
        return -1;
    }
    return 0;
}
#endif
