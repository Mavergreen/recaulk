#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

int main(void) {
    char directory[] = "/tmp/mkostemps-test.XXXXXX";
    char path[1024], other[1024];
    struct stat st;
    int fd, fd2;
    umask(022);
    assert(mkdtemp(directory));
    snprintf(path, sizeof(path), "%s/file.XXXXXX.txt", directory);
    fd = mkostemps(path, 4, O_CLOEXEC | O_APPEND);
    assert(fd >= 0);
    assert(strcmp(path + strlen(path) - 4, ".txt") == 0);
    assert(fcntl(fd, F_GETFD) & FD_CLOEXEC);
    assert(fcntl(fd, F_GETFL) & O_APPEND);
    assert(fstat(fd, &st) == 0 && (st.st_mode & 0777) == 0600);
    assert(write(fd, "a", 1) == 1);
    assert(lseek(fd, 0, SEEK_SET) == 0);
    assert(write(fd, "b", 1) == 1);
    assert(fstat(fd, &st) == 0 && st.st_size == 2);
    snprintf(other, sizeof(other), "%s/file.XXXXXX.txt", directory);
    fd2 = mkostemps(other, 4, 0);
    assert(fd2 >= 0 && strcmp(path, other) != 0);
    assert(!(fcntl(fd2, F_GETFD) & FD_CLOEXEC));
    close(fd2); unlink(other);
    /* Use a literal name: a generated name could itself end in X. */
    snprintf(other, sizeof(other), "%s/existing.txt", directory);
    assert(rename(path, other) == 0);
    errno = 0;
    assert(mkostemps(other, 4, 0) == -1 && errno == EEXIST);
    assert(fstat(fd, &st) == 0 && st.st_size == 2);
    close(fd); unlink(other);
    snprintf(path, sizeof(path), "%s/no-suffix.XXXXXX", directory);
    fd = mkostemps(path, 0, O_CLOEXEC);
    assert(fd >= 0); close(fd); unlink(path);
    snprintf(path, sizeof(path), "%s/invalid.XXXXXX.txt", directory);
    assert(mkostemps(path, -1, 0) == -1 && errno == EINVAL);
    assert(mkostemps(path, 4096, 0) == -1 && errno == EINVAL);
    assert(mkostemps(path, 4, O_TRUNC) == -1 && errno == EINVAL);
    assert(access(path, F_OK) == -1);
    snprintf(path, sizeof(path), "%s/missing/file.XXXXXX.txt", directory);
    assert(mkostemps(path, 4, 0) == -1 && errno == ENOENT);
    assert(rmdir(directory) == 0);
    puts("PASS: mkostemps suffix, exclusivity, permissions, flags and errors");
    return 0;
}
