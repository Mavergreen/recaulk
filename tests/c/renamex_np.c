/* spec: README.md "Renaming without replacing" -- each branch, through renamex_np and renameatx_np. Above all:
   RENAME_EXCL never removes or replaces a file it did not create. Every case snapshots both directories
   first and checks afterwards that each entry but the old name is still there, the same file, the same
   bytes (tests/c/rename_excl_races.c holds the races, which need hooks). */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int failures;
#define CHECK(cond) do { if (!(cond)) { fprintf(stderr, "FAIL %s line %d: %s (errno %d)\n", via, __LINE__, #cond, errno); failures++; } } while (0)

static const char *via;
static int fd1, fd2, devfd;
static char top[PATH_MAX];
static int folds_case;

struct ent { char path[96]; ino_t ino; mode_t mode; char body[64]; };
struct snap { struct ent e[32]; int n; };

/* spec: the snapshot's own -- "d1/<name>" or "d2/<name>" as readdir spells it, so a case-only rename shows */
static void take(struct snap *s) {
    const char *dirs[] = { "d1", "d2" };
    size_t i;
    s->n = 0;
    for (i = 0; i < 2; i++) {
        DIR *d = opendir(dirs[i]);
        struct dirent *de;
        if (!d) { perror(dirs[i]); exit(2); }
        while ((de = readdir(d)) != NULL) {
            struct ent *e;
            struct stat st;
            if (strcmp(de->d_name, ".") == 0 || strcmp(de->d_name, "..") == 0) continue;
            if (s->n == 32) { fprintf(stderr, "snapshot full\n"); exit(2); }
            e = &s->e[s->n++];
            snprintf(e->path, sizeof e->path, "%s/%s", dirs[i], de->d_name);
            if (lstat(e->path, &st) != 0) { perror(e->path); exit(2); }
            e->ino = st.st_ino;
            e->mode = st.st_mode;
            memset(e->body, 0, sizeof e->body);
            if (S_ISLNK(st.st_mode)) {
                if (readlink(e->path, e->body, sizeof e->body - 1) < 0) { perror(e->path); exit(2); }
            } else if (S_ISREG(st.st_mode)) {
                FILE *f = fopen(e->path, "r");
                if (!f) { perror(e->path); exit(2); }
                (void)fread(e->body, 1, sizeof e->body - 1, f);
                fclose(f);
            }
        }
        closedir(d);
    }
}

static const struct ent *find(const struct snap *s, const char *path) {
    int i;
    for (i = 0; i < s->n; i++) if (strcmp(s->e[i].path, path) == 0) return &s->e[i];
    return NULL;
}

/* spec: README.md "Renaming without replacing" -- the invariant: every entry before the call but `except`
   is there after it, the same file with the same bytes. `except` is the old name, or NULL when the call
   failed and must have left everything, the old name too, as it was. */
static void untouched(const struct snap *before, const char *except, int line) {
    struct snap after;
    int i;
    take(&after);
    for (i = 0; i < before->n; i++) {
        const struct ent *b = &before->e[i], *a;
        if (except && strcmp(b->path, except) == 0) continue;
        a = find(&after, b->path);
        if (!a || a->ino != b->ino || a->mode != b->mode || memcmp(a->body, b->body, sizeof a->body) != 0) {
            fprintf(stderr, "FAIL %s line %d: %s was %s\n", via, line, b->path, a ? "changed" : "removed");
            failures++;
        }
    }
}

/* spec: the test's own -- `from` and `to` are "d1/<name>", "d2/<name>" or "/dev/<name>"; renameatx_np gets
   the directory's descriptor and the name in it */
static int at(const char *path, const char **name) {
    if (strncmp(path, "d1/", 3) == 0) { *name = path + 3; return fd1; }
    if (strncmp(path, "d2/", 3) == 0) { *name = path + 3; return fd2; }
    if (strncmp(path, "/dev/", 5) == 0) { *name = path + 5; return devfd; }
    *name = path;
    return AT_FDCWD;
}

static int mv(const char *from, const char *to, unsigned int flags) {
    const char *f, *t;
    int ff, tf;
    if (strcmp(via, "renamex_np") == 0) return renamex_np(from, to, flags);
    ff = at(from, &f);
    tf = at(to, &t);
    return renameatx_np(ff, f, tf, t, flags);
}

/* spec: the test's own -- RENAME_EXCL from `from` to `to` must fail with `want`, leaving everything */
#define REFUSES(from, to, want) do { struct snap s_; take(&s_); errno = 0; \
    if (mv(from, to, RENAME_EXCL) != -1 || errno != (want)) { \
        fprintf(stderr, "FAIL %s line %d: %s -> %s gave errno %d, not %s\n", via, __LINE__, from, to, errno, #want); \
        failures++; } \
    untouched(&s_, NULL, __LINE__); } while (0)

/* spec: the test's own -- RENAME_EXCL from `from` to `to` must succeed, leaving everything but `from` */
#define MOVES(from, to) do { struct snap s_; take(&s_); errno = 0; \
    if (mv(from, to, RENAME_EXCL) != 0) { \
        fprintf(stderr, "FAIL %s line %d: %s -> %s failed (errno %d)\n", via, __LINE__, from, to, errno); failures++; } \
    untouched(&s_, from, __LINE__); } while (0)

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

static nlink_t links(const char *path) {
    struct stat st;
    return lstat(path, &st) == 0 ? st.st_nlink : 0;
}

/* spec: the test's own -- empties d1 and d2 whatever a case left there (flags, directories, links), then
   puts d1/x back */
static void reset(void) {
    const char *dirs[] = { "d1", "d2" };
    size_t i;
    (void)chflags("d1", 0);
    (void)chflags("d2", 0);
    for (i = 0; i < 2; i++) {
        DIR *d = opendir(dirs[i]);
        struct dirent *de;
        char p[PATH_MAX];
        if (!d) { perror(dirs[i]); exit(2); }
        while ((de = readdir(d)) != NULL) {
            if (strcmp(de->d_name, ".") == 0 || strcmp(de->d_name, "..") == 0) continue;
            snprintf(p, sizeof p, "%s/%s", dirs[i], de->d_name);
            (void)lchflags(p, 0);
            if (unlink(p) != 0 && rmdir(p) != 0) { perror(p); exit(2); }
        }
        closedir(d);
    }
    put("d1/x", "x");
}

static void cases(void) {
    struct stat before, after;
    char probe[64], a[PATH_MAX], b[PATH_MAX];
    unsigned int other[] = { RENAME_SWAP, RENAME_SWAP | RENAME_EXCL, RENAME_SECLUDE, RENAME_SECLUDE | RENAME_EXCL,
                             0x8, RENAME_EXCL | 0x8, 0x80000000u };
    size_t i;

    reset();
    CHECK(lstat("d1/x", &before) == 0);
    MOVES("d1/x", "d2/y");
    CHECK(absent("d1/x"));
    CHECK(holds("d2/y", "x") == 1);
    CHECK(lstat("d2/y", &after) == 0 && after.st_ino == before.st_ino && after.st_nlink == 1);

    reset();
    put("d2/y", "y");
    REFUSES("d1/x", "d2/y", EEXIST);

    reset();
    CHECK(symlink("nowhere", "d2/y") == 0);
    REFUSES("d1/x", "d2/y", EEXIST);

    reset();
    CHECK(mkdir("d2/y", 0700) == 0);
    REFUSES("d1/x", "d2/y", EEXIST);

    /* spec: README.md "Renaming without replacing" -- another hard link of the same file at the new name is
       another entry: EEXIST, as 10.12 answers */
    reset();
    CHECK(link("d1/x", "d2/y") == 0);
    REFUSES("d1/x", "d2/y", EEXIST);

    /* spec: README.md "Renaming without replacing" -- the same path: one entry with one link, so renameat,
       which leaves it, and 0 as 10.12 answers; with a second link anywhere, EEXIST (a refusal 10.12 does not
       make) */
    reset();
    CHECK(lstat("d1/x", &before) == 0);
    MOVES("d1/x", "d1/x");
    CHECK(lstat("d1/x", &after) == 0 && after.st_ino == before.st_ino && holds("d1/x", "x") == 1);
    reset();
    CHECK(link("d1/x", "d2/z") == 0);
    REFUSES("d1/x", "d1/x", EEXIST);
    /* spec: README.md "Renaming without replacing" -- the same entry spelled by two directories: EEXIST, a
       refusal 10.12 does not make (window (d)) */
    reset();
    REFUSES("d1/x", "d2/../d1/x", EEXIST);

    /* spec: README.md "Renaming without replacing" -- a case-only rename on a volume that folds case is the
       same entry: one link renames it, as 10.12 does; a second link refuses with EEXIST. Where case counts,
       X is a free name and the file moves by link and unlink, whatever its links. */
    reset();
    CHECK(lstat("d1/x", &before) == 0);
    MOVES("d1/x", "d1/X");
    {
        struct snap s;
        take(&s);
        CHECK(find(&s, "d1/X") != NULL && find(&s, "d1/x") == NULL);
    }
    CHECK(lstat("d1/X", &after) == 0 && after.st_ino == before.st_ino);
    reset();
    CHECK(link("d1/x", "d2/z") == 0);
    if (folds_case) {
        REFUSES("d1/x", "d1/X", EEXIST);
    } else {
        MOVES("d1/x", "d1/X");
        CHECK(links("d1/X") == 2 && absent("d1/x"));
    }

    /* spec: README.md "Renaming without replacing" -- a name in another Unicode normalisation: one entry on a
       volume that normalises (HFS+), a free name elsewhere; the file moves either way */
    reset();
    CHECK(rename("d1/x", "d1/\xc3\xa9") == 0);
    MOVES("d1/\xc3\xa9", "d1/e\xcc\x81");
    CHECK(holds("d1/e\xcc\x81", "x") == 1);

    /* spec: README.md "Renaming without replacing" -- a file with other links moves to a free name and keeps
       them */
    reset();
    CHECK(link("d1/x", "d2/z") == 0);
    MOVES("d1/x", "d2/y");
    CHECK(absent("d1/x") && links("d2/y") == 2 && links("d2/z") == 2);

    /* spec: README.md "Renaming without replacing" -- a new name ending in a slash names a directory: EEXIST
       when one is there, else the lookup's error, as 10.12 answers */
    reset();
    REFUSES("d1/x", "d2/y/", ENOENT);
    reset();
    put("d2/y", "y");
    REFUSES("d1/x", "d2/y/", ENOTDIR);
    reset();
    CHECK(mkdir("d2/y", 0700) == 0);
    REFUSES("d1/x", "d2/y/", EEXIST);

    /* spec: POSIX renameat -- an absolute path ignores the descriptor */
    reset();
    snprintf(a, sizeof a, "%s/d1/x", top);
    snprintf(b, sizeof b, "%s/d2/y", top);
    {
        struct snap s;
        take(&s);
        errno = 0;
        CHECK(renameatx_np(fd2, a, fd1, b, RENAME_EXCL) == 0);
        untouched(&s, "d1/x", __LINE__);
    }
    CHECK(absent("d1/x") && holds("d2/y", "x") == 1);

    reset();
    REFUSES("d1/missing", "d2/y", ENOENT);
    CHECK(absent("d2/y"));

    /* platform: xnu-2422's link(2) links a directory its owner names on HFS+ (VFC_VFSDIRLINKS) when the
       two parents differ, so only this check keeps a directory from moving by link and unlink there */
    reset();
    CHECK(mkdir("d1/dir", 0700) == 0);
    REFUSES("d1/dir", "d2/y", ENOTSUP);

    /* platform: xnu-2422's link(2) follows a symbolic link, so on 10.9 the check after the link refuses
       one too (README.md "Renaming without replacing"); the two checks are not told apart here, and
       tests/c/rename_excl_races.c's swapped-name case is the one only the check after the link catches */
    reset();
    CHECK(symlink("x", "d1/l") == 0);
    REFUSES("d1/l", "d2/y", ENOTSUP);
    CHECK(links("d1/x") == 1);

    for (i = 0; i < sizeof other / sizeof other[0]; i++) {
        struct snap s;
        reset();
        put("d2/y", "y");
        take(&s);
        errno = 0;
        if (mv("d1/x", "d2/y", other[i]) != -1 || errno != ENOTSUP) {
            fprintf(stderr, "FAIL %s: flags 0x%x moved, or failed other than with ENOTSUP (errno %d)\n", via, other[i], errno);
            failures++;
        }
        untouched(&s, NULL, __LINE__);
        reset();
        take(&s);
        errno = 0;
        if (mv("d1/x", "d2/y", other[i]) != -1 || errno != ENOTSUP) {
            fprintf(stderr, "FAIL %s: flags 0x%x to a free name moved, or failed other than with ENOTSUP (errno %d)\n", via, other[i], errno);
            failures++;
        }
        untouched(&s, NULL, __LINE__);
        CHECK(absent("d2/y"));
    }

    reset();
    put("d2/y", "y");
    CHECK(mv("d1/x", "d2/y", 0) == 0);
    CHECK(absent("d1/x") && holds("d2/y", "x") == 1);

    /* spec: README.md "Renaming without replacing" -- an immutable or append-only file: EPERM, as rename(2)
       and 10.12 answer */
    reset();
    CHECK(chflags("d1/x", UF_IMMUTABLE) == 0);
    REFUSES("d1/x", "d2/y", EPERM);
    reset();
    CHECK(chflags("d1/x", UF_APPEND) == 0);
    REFUSES("d1/x", "d2/y", EPERM);

    /* spec: README.md "Renaming without replacing" -- link(2)'s EPERM, here from an immutable new directory,
       reads as a volume without hard links: ENOTSUP, where 10.12 answers EPERM */
    reset();
    CHECK(chflags("d2", UF_IMMUTABLE) == 0);
    errno = 0;
    CHECK(rename("d1/x", "d2/probe") == -1 && errno == EPERM);
    REFUSES("d1/x", "d2/y", ENOTSUP);

    /* spec: README.md "Renaming without replacing" -- an immutable old directory takes no unlink, so the
       link is undone */
    reset();
    CHECK(chflags("d1", UF_IMMUTABLE) == 0);
    errno = 0;
    CHECK(rename("d1/x", "d2/probe") == -1 && errno == EPERM);
    REFUSES("d1/x", "d2/y", EPERM);
    CHECK(absent("d2/y"));

    /* spec: README.md "Renaming without replacing" -- and when the undo fails too (an append-only new
       directory takes no unlink either), unlink's EPERM stands and both names remain */
    reset();
    CHECK(chflags("d1", UF_IMMUTABLE) == 0 && chflags("d2", UF_APPEND) == 0);
    {
        struct snap s;
        take(&s);
        errno = 0;
        CHECK(mv("d1/x", "d2/y", RENAME_EXCL) == -1 && errno == EPERM);
        untouched(&s, NULL, __LINE__);
    }
    CHECK(holds("d1/x", "x") == 1 && holds("d2/y", "x") == 1 && links("d1/x") == 2);

    /* platform: /dev is devfs, another volume than the test's directory; xnu-2422's link(2) checks the
       volume before the directory's permission, so it refuses with EXDEV. Its rename(2) checks the
       permission first and gives EACCES (run 51810172714), so link(2) alone is the control */
    reset();
    snprintf(probe, sizeof probe, "/dev/recaulk-renamex-%ld", (long)getpid());
    errno = 0;
    if (link("d1/x", probe) == 0 || errno != EXDEV) {
        fprintf(stderr, "FAIL %s: cannot exercise EXDEV: link(2) into /dev gave errno %d, not EXDEV\n", via, errno);
        failures++;
        unlink(probe);
    }
    REFUSES("d1/x", probe, EXDEV);
    CHECK(absent(probe));
}

int main(void) {
    const char *tmp = getenv("TMPDIR");
    struct stat st;
    snprintf(top, sizeof top, "%s/recaulk-renamex.XXXXXX", tmp && *tmp ? tmp : "/tmp");
    if (!mkdtemp(top) || chdir(top) != 0 || mkdir("d1", 0700) != 0 || mkdir("d2", 0700) != 0) {
        perror("setup"); return 2;
    }
    fd1 = open("d1", O_RDONLY);
    fd2 = open("d2", O_RDONLY);
    devfd = open("/dev", O_RDONLY);
    if (fd1 < 0 || fd2 < 0 || devfd < 0) { perror("open"); return 2; }
    reset();
    folds_case = lstat("d1/X", &st) == 0;
    printf("volume %s case\n", folds_case ? "folds" : "keeps");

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
