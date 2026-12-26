/* spec: electron/tests/launcher/run.py -- asks, the way the launcher starts its dialog, whether osascript can start here;
         the script it would run shows nothing */
#include <spawn.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>

int main(void) {
    char program[] = "/usr/bin/osascript", flag[] = "-e", script[] = "return 1";
    char *argv[] = {program, flag, script, NULL}, *envp[] = {NULL};
    pid_t pid;
    int rc = posix_spawn(&pid, program, NULL, NULL, argv, envp);
    printf("posix_spawn: %s\n", strerror(rc));
    if (rc == 0) waitpid(pid, NULL, 0);
    return rc != 0;
}
