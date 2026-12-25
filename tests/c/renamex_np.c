/* Each branch of README.md "Renaming without replacing", through renamex_np and renameatx_np. */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int failures;
#define CHECK(cond) do { if (!(cond)) { fprintf(stderr, "FAIL %s line %d: %s (errno %d)\n", via, __LINE__, #cond, errno); failures++; } } while (0)

static const char *via;
static int fd1, fd2, devfd;

/* Moves d1/<from> to d2/<to>, or to /dev/<to> when xdev is set. */
static int mv(const char *from, const char *to, unsigned int flags, int xdev) {
    char a[64], b[96];
    if (strcmp(via, "renameatx_np") == 0) return renameatx_np(fd1, from, xdev ? devfd : fd2, to, flags);
    snprintf(a, sizeof a, "d1/%s", from);
    snprintf(b, sizeof b, xdev ? "/dev/%s" : "d2/%s", to);
    return renamex_np(a, b, flags);
}

static void put(const char *path, const char *text) {
    FILE *f = fopen(path, "w");
    if (!f || fputs(text, f) < 0 || fclose(f) != 0) { perror(path); exit(2); }
}

/* 1 when path holds exactly text, 0 when it differs, -1 when it cannot be read */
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

static void reset(void) {
    unlink("d1/x"); unlink("d1/l"); rmdir("d1/dir"); unlink("d2/y");
    put("d1/x", "x");
}

static void cases(void) {
    struct stat before, after;
    char probe[64];
    unsigned int other[] = { RENAME_SWAP, RENAME_SWAP | RENAME_EXCL, RENAME_SECLUDE, RENAME_SECLUDE | RENAME_EXCL,
                             0x8, RENAME_EXCL | 0x8, 0x80000000u };
    size_t i;

    reset();
    CHECK(lstat("d1/x", &before) == 0);
    CHECK(mv("x", "y", RENAME_EXCL, 0) == 0);
    CHECK(absent("d1/x"));
    CHECK(holds("d2/y", "x") == 1);
    CHECK(lstat("d2/y", &after) == 0 && after.st_ino == before.st_ino && after.st_nlink == 1);

    reset();
    put("d2/y", "y");
    errno = 0;
    CHECK(mv("x", "y", RENAME_EXCL, 0) == -1 && errno == EEXIST);
    CHECK(holds("d1/x", "x") == 1 && holds("d2/y", "y") == 1);

    reset();
    CHECK(symlink("nowhere", "d2/y") == 0);
    errno = 0;
    CHECK(mv("x", "y", RENAME_EXCL, 0) == -1 && errno == EEXIST);
    CHECK(holds("d1/x", "x") == 1 && lstat("d2/y", &after) == 0 && S_ISLNK(after.st_mode));

    reset();
    errno = 0;
    CHECK(mv("missing", "y", RENAME_EXCL, 0) == -1 && errno == ENOENT);
    CHECK(absent("d2/y"));

    reset();
    CHECK(mkdir("d1/dir", 0700) == 0);
    errno = 0;
    CHECK(mv("dir", "y", RENAME_EXCL, 0) == -1 && errno == ENOTSUP);
    CHECK(lstat("d1/dir", &after) == 0 && S_ISDIR(after.st_mode) && absent("d2/y"));

    reset();
    CHECK(symlink("x", "d1/l") == 0);
    errno = 0;
    CHECK(mv("l", "y", RENAME_EXCL, 0) == -1 && errno == ENOTSUP);
    CHECK(lstat("d1/l", &after) == 0 && S_ISLNK(after.st_mode) && absent("d2/y"));

    for (i = 0; i < sizeof other / sizeof other[0]; i++) {
        reset();
        put("d2/y", "y");
        errno = 0;
        if (mv("x", "y", other[i], 0) != -1 || errno != ENOTSUP) {
            fprintf(stderr, "FAIL %s: flags 0x%x moved, or failed other than with ENOTSUP (errno %d)\n", via, other[i], errno);
            failures++;
        }
        CHECK(holds("d1/x", "x") == 1 && holds("d2/y", "y") == 1);
        reset();
        errno = 0;
        if (mv("x", "y", other[i], 0) != -1 || errno != ENOTSUP) {
            fprintf(stderr, "FAIL %s: flags 0x%x to a free name moved, or failed other than with ENOTSUP (errno %d)\n", via, other[i], errno);
            failures++;
        }
        CHECK(holds("d1/x", "x") == 1 && absent("d2/y"));
    }

    reset();
    put("d2/y", "y");
    CHECK(mv("x", "y", 0, 0) == 0);
    CHECK(absent("d1/x") && holds("d2/y", "x") == 1);

    /* An immutable source directory takes the link but refuses the unlink, so the link is undone. */
    reset();
    CHECK(chflags("d1", UF_IMMUTABLE) == 0);
    errno = 0;
    CHECK(rename("d1/x", "d2/probe") == -1 && errno == EPERM);
    errno = 0;
    CHECK(mv("x", "y", RENAME_EXCL, 0) == -1 && errno == EPERM);
    CHECK(chflags("d1", 0) == 0);
    CHECK(holds("d1/x", "x") == 1 && absent("d2/y"));

    /* /dev is devfs, another volume than the test's directory; xnu-2422's link(2) checks the volume before
       the directory's permission, so it refuses with EXDEV, as rename(2) does. */
    reset();
    snprintf(probe, sizeof probe, "/dev/recaulk-renamex-%ld", (long)getpid());
    errno = 0;
    if (link("d1/x", probe) == 0 || errno != EXDEV) {
        fprintf(stderr, "FAIL %s: cannot exercise EXDEV: link(2) into /dev gave errno %d, not EXDEV\n", via, errno);
        failures++;
        unlink(probe);
    }
    errno = 0;
    CHECK(rename("d1/x", probe) == -1 && errno == EXDEV);
    errno = 0;
    CHECK(mv("x", probe + 5, RENAME_EXCL, 1) == -1 && errno == EXDEV);
    CHECK(holds("d1/x", "x") == 1 && absent(probe));
}

int main(void) {
    const char *tmp = getenv("TMPDIR");
    char top[1024];
    snprintf(top, sizeof top, "%s/recaulk-renamex.XXXXXX", tmp && *tmp ? tmp : "/tmp");
    if (!mkdtemp(top) || chdir(top) != 0 || mkdir("d1", 0700) != 0 || mkdir("d2", 0700) != 0) {
        perror("setup"); return 2;
    }
    fd1 = open("d1", O_RDONLY);
    fd2 = open("d2", O_RDONLY);
    devfd = open("/dev", O_RDONLY);
    if (fd1 < 0 || fd2 < 0 || devfd < 0) { perror("open"); return 2; }

    via = "renamex_np";
    cases();
    via = "renameatx_np";
    cases();

    reset();
    unlink("d1/x");
    rmdir("d1"); rmdir("d2");
    if (chdir("/") == 0) rmdir(top);
    if (failures) { fprintf(stderr, "%d failures\n", failures); return 1; }
    puts("renamex_np OK");
    return 0;
}
