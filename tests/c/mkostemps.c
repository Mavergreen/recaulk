#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

int main(void)
{
    char path[] = "recaulk.XXXXXX.sock";
    struct stat st;
    mode_t mask = umask(0);
    int fd = mkostemps(path, 5, O_CLOEXEC | O_APPEND);
    umask(mask);
    assert(fd >= 0);
    assert(strcmp(path + 14, ".sock") == 0);
    assert(fstat(fd, &st) == 0 && (st.st_mode & 0777) == 0600);
    int status = fcntl(fd, F_GETFL);
    assert(status >= 0 && (status & (O_APPEND | O_ACCMODE)) == (O_APPEND | O_RDWR));
    assert(fcntl(fd, F_GETFD) == FD_CLOEXEC);
    assert(close(fd) == 0);
    assert(unlink(path) == 0);

    char invalid[] = "recaulk.XXXXXX.sock";
    assert(mkostemps(invalid, 5, O_CREAT) == -1 && errno == EINVAL);
    assert(mkostemps(invalid, -1, 0) == -1 && errno == EINVAL);
    return 0;
}
