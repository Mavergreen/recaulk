/* A Recaulk copy built as a bundle linking librecaulk.a: it exports the posix_spawn actions calls its own copy
 * carries as sp_*, so the host can add a chdir action in one copy and spawn in another. */
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;
int posix_spawn_file_actions_addchdir_np(posix_spawn_file_actions_t *file_actions, const char *path);

#define EXPORT __attribute__((visibility("default")))

EXPORT int sp_init(posix_spawn_file_actions_t *fa) { return posix_spawn_file_actions_init(fa); }
EXPORT int sp_destroy(posix_spawn_file_actions_t *fa) { return posix_spawn_file_actions_destroy(fa); }
EXPORT int sp_addinherit(posix_spawn_file_actions_t *fa, int fd) { return posix_spawn_file_actions_addinherit_np(fa, fd); }
EXPORT int sp_addchdir(posix_spawn_file_actions_t *fa, const char *dir) {
    return posix_spawn_file_actions_addchdir_np(fa, dir);
}

/* Spawn /usr/bin/true with no actions object, and wait for it. Returns the spawn error, or -1 if it failed, or 0. */
EXPORT int sp_true_no_actions(void) {
    char *const argv[] = { "true", NULL };
    pid_t pid;
    int status, rc = posix_spawn(&pid, "/usr/bin/true", NULL, NULL, argv, environ);
    if (rc) return rc;
    if (waitpid(pid, &status, 0) != pid || !WIFEXITED(status) || WEXITSTATUS(status)) return -1;
    return 0;
}

/* Spawn /bin/pwd with fa, its standard output to outfd, and wait for it. Returns the spawn error, or -1 if it
 * failed, or 0. */
EXPORT int sp_pwd(posix_spawn_file_actions_t *fa, int outfd) {
    char *const argv[] = { "pwd", NULL };
    pid_t pid;
    int status, rc = posix_spawn_file_actions_adddup2(fa, outfd, 1);
    if (rc) return rc;
    rc = posix_spawn(&pid, "/bin/pwd", fa, NULL, argv, environ);
    if (rc) return rc;
    if (waitpid(pid, &status, 0) != pid || !WIFEXITED(status) || WEXITSTATUS(status)) return -1;
    return 0;
}
