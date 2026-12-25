/*
 * mkostemp and mkostemps honour every flag they accept, as 10.12's do: the descriptor is O_RDWR on every path,
 * O_SHLOCK and O_EXLOCK are held when they return, by the descriptor that created the file (another open cannot
 * take LOCK_EX), O_CLOEXEC survives the lock path, and O_APPEND appends.
 */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

static int failures;

#define CHECK(cond, ...) do { if (!(cond)) { printf("FAIL: " __VA_ARGS__); printf("\n"); failures++; } } while (0)

/* Make a file with the function named, from a template with a suffix (mkostemps) or without (mkostemp). */
static int make(int with_suffix, char *path, size_t size, const char *dir, int flags)
{
    snprintf(path, size, with_suffix ? "%s/flags.XXXXXX.tmp" : "%s/flags.XXXXXX", dir);
    return with_suffix ? mkostemps(path, 4, flags) : mkostemp(path, flags);
}

static int lockable_by_another(const char *path, int how)
{
    int fd = open(path, O_RDONLY);
    if (fd < 0) return -1;
    int ok = flock(fd, how | LOCK_NB) == 0;
    int err = errno;
    close(fd);
    errno = err;
    return ok;
}

static void check_flags(int with_suffix, const char *dir)
{
    const char *fn = with_suffix ? "mkostemps" : "mkostemp";
    static const struct { int flags; const char *name; } cases[] = {
        { O_EXLOCK, "O_EXLOCK" },
        { O_SHLOCK, "O_SHLOCK" },
        { O_EXLOCK | O_CLOEXEC, "O_EXLOCK|O_CLOEXEC" },
        { O_SHLOCK | O_CLOEXEC | O_APPEND, "O_SHLOCK|O_CLOEXEC|O_APPEND" },
        { O_CLOEXEC, "O_CLOEXEC" },
        { O_APPEND, "O_APPEND" },
        { 0, "0" },
    };
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        int flags = cases[i].flags;
        char path[1024];
        int fd = make(with_suffix, path, sizeof path, dir, flags);
        if (fd < 0) { CHECK(0, "%s(%s) failed: %s", fn, cases[i].name, strerror(errno)); continue; }

        int fl = fcntl(fd, F_GETFL);
        CHECK((fl & O_ACCMODE) == O_RDWR, "%s(%s) gave a descriptor whose access mode is %d, not O_RDWR",
              fn, cases[i].name, fl & O_ACCMODE);
        int fdfl = fcntl(fd, F_GETFD);
        CHECK(!(flags & O_CLOEXEC) == !(fdfl & FD_CLOEXEC), "%s(%s) gave a descriptor with FD_CLOEXEC %s",
              fn, cases[i].name, (fdfl & FD_CLOEXEC) ? "set" : "clear");
        CHECK(!(flags & O_APPEND) == !(fl & O_APPEND), "%s(%s) gave a descriptor with O_APPEND %s",
              fn, cases[i].name, (fl & O_APPEND) ? "set" : "clear");

        if (flags & (O_EXLOCK | O_SHLOCK)) {
            int r = lockable_by_another(path, LOCK_EX);
            CHECK(r == 0 && errno == EWOULDBLOCK, "%s(%s): another open took LOCK_EX|LOCK_NB (%d, %s); the lock must be held",
                  fn, cases[i].name, r, strerror(errno));
            r = lockable_by_another(path, LOCK_SH);
            CHECK(r == !(flags & O_EXLOCK), "%s(%s): another open's LOCK_SH|LOCK_NB %s", fn, cases[i].name,
                  r ? "succeeded" : "failed");
        }

        if (flags & O_APPEND) {
            CHECK(write(fd, "a", 1) == 1, "%s(%s): write failed: %s", fn, cases[i].name, strerror(errno));
            lseek(fd, 0, SEEK_SET);
            CHECK(write(fd, "b", 1) == 1, "%s(%s): write failed: %s", fn, cases[i].name, strerror(errno));
            char buf[4] = { 0 };
            CHECK(pread(fd, buf, sizeof buf - 1, 0) == 2 && strcmp(buf, "ab") == 0,
                  "%s(%s): after a write, a seek to 0 and a write, the file holds '%s', not 'ab'", fn, cases[i].name, buf);
        }
        unlink(path);
        close(fd);
    }
}

int main(void)
{
    char dir[] = "/tmp/mkostemps_flags.XXXXXX";
    if (!mkdtemp(dir)) { printf("FAIL: mkdtemp: %s\n", strerror(errno)); return 1; }
    for (int s = 0; s <= 1; s++) {
        check_flags(s, dir);
    }
    rmdir(dir);
    if (failures) return 1;
    printf("mkostemps_flags: all passed\n");
    return 0;
}
