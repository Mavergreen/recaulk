/* spec: README.md "Renaming without replacing" -- the races, made to happen at a chosen step by hooks
   around fstatat, linkat and unlinkat in src/backfills/rename_excl.h itself. In each, RENAME_EXCL removes
   or replaces no file it did not create; the last cases make windows (b) and (c) happen at the step
   README.md names. Making them happen shows where they open, not that there is no other. */
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int failures;
static const char *what;
#define CHECK(cond) do { if (!(cond)) { fprintf(stderr, "FAIL %s line %d: %s (errno %d)\n", what, __LINE__, #cond, errno); failures++; } } while (0)

/* spec: the test's own -- before each hooked call, `step` gets the call ('s' fstatat, 'l' linkat, 'u'
   unlinkat) and how many of that call came before it plus one; it may move files as another process
   would, and returns 0 to make the call or an errno to fail it */
static int (*step)(char call, int n);
static int stats, linksmade, unlinks;

static int hook_fstatat(int fd, const char *p, struct stat *st, int fl) {
    int err = step ? step('s', ++stats) : (++stats, 0);
    if (err) { errno = err; return -1; }
    return fstatat(fd, p, st, fl);
}

/* platform: xnu-2422's link(2) follows a symbolic link; linkat with AT_SYMLINK_FOLLOW does that on a kernel
   whose link(2) does not, and MacPorts' linkat on 10.9 (its link(2), which follows) refuses the flag with
   EINVAL */
static int hook_linkat(int a, const char *b, int c, const char *d, int f) {
    int err = step ? step('l', ++linksmade) : (++linksmade, 0), r;
    if (err) { errno = err; return -1; }
    r = linkat(a, b, c, d, f | AT_SYMLINK_FOLLOW);
    if (r != 0 && errno == EINVAL) r = linkat(a, b, c, d, f);
    return r;
}

static int hook_unlinkat(int fd, const char *p, int fl) {
    int err = step ? step('u', ++unlinks) : (++unlinks, 0);
    if (err) { errno = err; return -1; }
    return unlinkat(fd, p, fl);
}

#define fstatat hook_fstatat
#define linkat hook_linkat
#define unlinkat hook_unlinkat
#include "../../src/backfills/rename_excl.h"
#undef fstatat
#undef linkat
#undef unlinkat

static void put(const char *path, const char *text) {
    FILE *f = fopen(path, "w");
    if (!f || fputs(text, f) < 0 || fclose(f) != 0) { perror(path); exit(2); }
}

static int holds(const char *path, const char *text) {
    char buf[64] = "";
    FILE *f = fopen(path, "r");
    size_t n;
    if (!f) return -1;
    n = fread(buf, 1, sizeof buf - 1, f);
    fclose(f);
    buf[n] = 0;
    return strcmp(buf, text) == 0;
}

static int absent(const char *path) {
    struct stat st;
    return lstat(path, &st) != 0 && errno == ENOENT;
}

static ino_t ino(const char *path) {
    struct stat st;
    return lstat(path, &st) == 0 ? st.st_ino : 0;
}

static nlink_t nlinks(const char *path) {
    struct stat st;
    return lstat(path, &st) == 0 ? st.st_nlink : 0;
}

/* spec: the test's own -- another process's moves, each the rename(2) it would make */
static void move(const char *a, const char *b) {
    if (rename(a, b) != 0) { perror(b); exit(2); }
}
static void swap_x_for_symlink(void) {
    move("w/x", "w/kept");
    if (symlink("theirs", "w/s") != 0) { perror("w/s"); exit(2); }
    move("w/s", "w/x");
}

/* spec: README.md "Renaming without replacing" -- the calls in order: fstatat 1 the old name, fstatat 2
   the new, link, fstatat 3 the new name after it, fstatat 4 the old name again, unlinkat 1 the old name;
   the undo is fstatat then unlinkat of the new name */
static int y_replaced_after_link(char c, int n) { if (c == 's' && n == 3) move("w/theirs", "w/y"); return 0; }
static int x_replaced_after_link(char c, int n) { if (c == 's' && n == 4) move("w/theirs", "w/x"); return 0; }
static int x_gone_after_link(char c, int n) { if (c == 's' && n == 4) move("w/x", "w/kept"); return 0; }
static int x_symlink_before_link(char c, int n) { if (c == 'l' && n == 1) swap_x_for_symlink(); return 0; }
static int check_after_link_fails(char c, int n) { return c == 's' && n == 3 ? EIO : 0; }
static int unlink_fails(char c, int n) { return c == 'u' && n == 1 ? EBUSY : 0; }
static int unlink_fails_y_replaced(char c, int n) {
    if (c == 'u' && n == 1) { move("w/theirs", "w/y"); return EBUSY; }
    return 0;
}
static int unlink_and_undo_fail(char c, int n) {
    if (c == 'u') return n == 1 ? EBUSY : EACCES;
    return 0;
}
/* spec: the test's own -- after the link, another process puts its file at the new name and makes the old
   name a symbolic link to it: from here this looks just like a link that followed a symbolic link */
static int theirs_at_y_x_symlink_to_y(char c, int n) {
    if (c == 's' && n == 3) {
        move("w/x", "w/kept");
        move("w/theirs", "w/y");
        if (symlink("y", "w/x") != 0) { perror("w/x"); exit(2); }
    }
    return 0;
}
/* spec: the test's own -- after the check of the new name, another process swaps the directory the new
   name goes through for one holding its own file of that name */
static int dir_swapped_after_check(char c, int n) {
    if (c == 's' && n == 2) {
        if (unlink("w/e") != 0 || mkdir("w/e", 0700) != 0) { perror("w/e"); exit(2); }
        put("w/e/x", "theirs");
    }
    return 0;
}
/* spec: README.md "Renaming without replacing" -- window (b): the old name replaced between its last check
   and its unlink */
static int window_b(char c, int n) { if (c == 'u' && n == 1) move("w/theirs", "w/x"); return 0; }
/* spec: README.md "Renaming without replacing" -- window (c): the new name replaced between the undo's
   check and its unlink, after the old name's unlink failed */
static int window_c(char c, int n) {
    if (c == 'u' && n == 1) return EBUSY;
    if (c == 'u' && n == 2) move("w/theirs", "w/y");
    return 0;
}
/* spec: the test's own -- the file gains or loses a second link between the two checks */
static int link_gained(char c, int n) {
    if (c == 's' && n == 2 && link("w/x", "w/z") != 0) { perror("w/z"); exit(2); }
    return 0;
}
static int link_lost(char c, int n) {
    if (c == 's' && n == 2 && unlink("w/z") != 0) { perror("w/z"); exit(2); }
    return 0;
}

static ino_t ours, theirs;
static int r, e;

/* spec: the test's own -- w/x holds "ours", w/theirs another file; moves w/x to w/y with `s` as the step */
static void run(const char *name, int (*s)(char, int)) {
    what = name;
    if (system("rm -rf w && mkdir w") != 0) { perror("reset"); exit(2); }
    put("w/x", "ours");
    put("w/theirs", "theirs");
    ours = ino("w/x");
    theirs = ino("w/theirs");
    stats = linksmade = unlinks = 0;
    step = s;
    errno = 0;
    r = recaulk_renameatx(AT_FDCWD, "w/x", AT_FDCWD, "w/y", RENAME_EXCL);
    e = errno;
    step = NULL;
}

int main(void) {
    const char *tmp = getenv("TMPDIR");
    char top[PATH_MAX];
    snprintf(top, sizeof top, "%s/recaulk-renamex-races.XXXXXX", tmp && *tmp ? tmp : "/tmp");
    if (!mkdtemp(top) || chdir(top) != 0) { perror("setup"); return 2; }

    run("plain", NULL);
    CHECK(r == 0 && absent("w/x") && holds("w/y", "ours") == 1 && ino("w/y") == ours && nlinks("w/y") == 1);
    CHECK(stats == 4 && linksmade == 1 && unlinks == 1);

    /* spec: README.md "Renaming without replacing" -- refused before any link: a symbolic link (which 10.9's
       link(2) would follow, so tests/c/renamex_np.c cannot tell this check from the one after the link), a
       directory (which link(2) refuses off HFS+), and a new name ending in a slash */
    what = "symbolic link as the old name";
    if (system("rm -rf w && mkdir w") != 0 || symlink("theirs", "w/x") != 0) { perror("setup"); return 2; }
    put("w/theirs", "theirs");
    linksmade = 0;
    errno = 0;
    CHECK(recaulk_renameatx(AT_FDCWD, "w/x", AT_FDCWD, "w/y", RENAME_EXCL) == -1 && errno == ENOTSUP);
    CHECK(linksmade == 0 && absent("w/y") && nlinks("w/theirs") == 1);
    what = "directory as the old name";
    if (system("rm -rf w && mkdir w w/x") != 0) { perror("setup"); return 2; }
    linksmade = 0;
    errno = 0;
    CHECK(recaulk_renameatx(AT_FDCWD, "w/x", AT_FDCWD, "w/y", RENAME_EXCL) == -1 && errno == ENOTSUP);
    CHECK(linksmade == 0 && absent("w/y"));
    what = "new name ending in a slash";
    if (system("rm -rf w && mkdir w") != 0) { perror("setup"); return 2; }
    put("w/x", "ours");
    linksmade = 0;
    errno = 0;
    CHECK(recaulk_renameatx(AT_FDCWD, "w/x", AT_FDCWD, "w/y/", RENAME_EXCL) == -1 && errno == ENOENT);
    CHECK(linksmade == 0 && absent("w/y") && holds("w/x", "ours") == 1);

    run("new name replaced after the link", y_replaced_after_link);
    CHECK(r == -1 && e == ENOTSUP);
    CHECK(ino("w/y") == theirs && holds("w/y", "theirs") == 1 && ino("w/x") == ours && nlinks("w/x") == 1);

    run("old name replaced after the link", x_replaced_after_link);
    CHECK(r == 0 && unlinks == 0);
    CHECK(ino("w/x") == theirs && holds("w/x", "theirs") == 1 && ino("w/y") == ours);

    run("old name moved away after the link", x_gone_after_link);
    CHECK(r == 0 && unlinks == 0 && absent("w/x") && ino("w/y") == ours && ino("w/kept") == ours);

    /* spec: README.md "Renaming without replacing" -- the check before the link saw a file; the link
       followed the symbolic link to theirs. Only the check after the link sees it, and it can't tell this
       from the next case, so it touches nothing: the new name stays a link to theirs, ENOTSUP */
    run("old name swapped for a symbolic link before the link", x_symlink_before_link);
    CHECK(r == -1 && e == ENOTSUP && unlinks == 0);
    CHECK(ino("w/y") == theirs && ino("w/theirs") == theirs && nlinks("w/theirs") == 2 && ino("w/kept") == ours);

    run("their file at the new name, the old name a symbolic link to it", theirs_at_y_x_symlink_to_y);
    CHECK(r == -1 && e == ENOTSUP && unlinks == 0);
    CHECK(ino("w/y") == theirs && holds("w/y", "theirs") == 1 && ino("w/kept") == ours);

    run("check after the link fails", check_after_link_fails);
    CHECK(r == -1 && e == EIO && unlinks == 0);
    CHECK(ino("w/x") == ours && ino("w/y") == ours && nlinks("w/x") == 2 && ino("w/theirs") == theirs);

    run("old name's unlink fails", unlink_fails);
    CHECK(r == -1 && e == EBUSY);
    CHECK(ino("w/x") == ours && nlinks("w/x") == 1 && absent("w/y"));

    run("old name's unlink fails, new name replaced", unlink_fails_y_replaced);
    CHECK(r == -1 && e == EBUSY && unlinks == 1);
    CHECK(ino("w/x") == ours && ino("w/y") == theirs && holds("w/y", "theirs") == 1);

    run("old name's unlink fails, then the undo's", unlink_and_undo_fail);
    CHECK(r == -1 && e == EBUSY && unlinks == 2);
    CHECK(ino("w/x") == ours && ino("w/y") == ours && nlinks("w/x") == 2);

    run("window (b)", window_b);
    CHECK(r == 0 && ino("w/y") == ours && absent("w/x") && absent("w/theirs"));

    run("window (c)", window_c);
    CHECK(r == -1 && e == EBUSY && ino("w/x") == ours && absent("w/y") && absent("w/theirs"));

    /* spec: README.md "Renaming without replacing" -- the same file by two directories is never renamed
       with renameat: a directory between could change before it, as here, and renameat would replace */
    what = "same file by two directories, one swapped after the check";
    if (system("rm -rf w && mkdir w w/d") != 0 || symlink("d", "w/e") != 0) { perror("setup"); return 2; }
    put("w/d/x", "ours");
    ours = ino("w/d/x");
    stats = linksmade = unlinks = 0;
    step = dir_swapped_after_check;
    errno = 0;
    r = recaulk_renameatx(AT_FDCWD, "w/d/x", AT_FDCWD, "w/e/x", RENAME_EXCL);
    e = errno;
    step = NULL;
    CHECK(r == -1 && e == EEXIST && linksmade == 0);
    CHECK(ino("w/d/x") == ours && holds("w/e/x", "theirs") == 1);

    /* spec: README.md "Renaming without replacing" -- the same path with one link is renamed with renameat
       only while both checks see one link: a link gained or lost in between refuses with EEXIST */
    what = "same path, a link gained between the checks";
    if (system("rm -rf w && mkdir w") != 0) { perror("setup"); return 2; }
    put("w/x", "ours");
    stats = 0;
    step = link_gained;
    errno = 0;
    CHECK(recaulk_renameatx(AT_FDCWD, "w/x", AT_FDCWD, "w/x", RENAME_EXCL) == -1 && errno == EEXIST);
    step = NULL;
    what = "same path, a link lost between the checks";
    if (system("rm -rf w && mkdir w") != 0) { perror("setup"); return 2; }
    put("w/x", "ours");
    if (link("w/x", "w/z") != 0) { perror("w/z"); return 2; }
    stats = 0;
    step = link_lost;
    errno = 0;
    CHECK(recaulk_renameatx(AT_FDCWD, "w/x", AT_FDCWD, "w/x", RENAME_EXCL) == -1 && errno == EEXIST);
    step = NULL;

    /* spec: README.md "Renaming without replacing" -- one directory by two descriptors is two directories
       to this check: EEXIST, a refusal 10.12 does not make */
    what = "same name by two descriptors of one directory";
    {
        int a, b;
        if (system("rm -rf w && mkdir w") != 0) { perror("setup"); return 2; }
        put("w/x", "ours");
        a = open("w", O_RDONLY);
        b = open("w", O_RDONLY);
        if (a < 0 || b < 0) { perror("w"); return 2; }
        errno = 0;
        CHECK(recaulk_renameatx(a, "x", b, "x", RENAME_EXCL) == -1 && errno == EEXIST);
        close(a);
        close(b);
    }

    if (system("rm -rf w") != 0 || chdir("/") != 0 || rmdir(top) != 0) { perror("cleanup"); return 2; }
    if (failures) { fprintf(stderr, "%d failures\n", failures); return 1; }
    puts("rename_excl races OK");
    return 0;
}
