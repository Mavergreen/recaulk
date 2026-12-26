// platform: CFNetwork on 10.9 opens a temporary file for a download cancelled before it had a destination, and neither
//       closes nor removes it. So those are what this process still has open, directly in the user's temporary directory,
//       that did not exist when it started. A program that makes such downloads calls this last.
//       One killed by its alarm or by a crash never gets here, and leaves its temporary files behind.
#import <fcntl.h>
#import <limits.h>
#import <sys/stat.h>
#import <time.h>
#import <unistd.h>

static void removeLeftovers(time_t begun) {
    char directory[PATH_MAX], real[PATH_MAX], path[PATH_MAX];
    if (!confstr(_CS_DARWIN_USER_TEMP_DIR, directory, sizeof directory) || !realpath(directory, real)) return;
    size_t length = strlen(real);
    for (int fd = 3; fd < getdtablesize(); fd++) {
        struct stat file;
        if (fstat(fd, &file) == 0 && S_ISREG(file.st_mode) && file.st_birthtimespec.tv_sec >= begun
            && fcntl(fd, F_GETPATH, path) == 0 && strncmp(path, real, length) == 0 && path[length] == '/'
            && !strchr(path + length + 1, '/'))
            unlink(path);
    }
}
