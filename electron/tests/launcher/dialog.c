/* spec: electron/tests/launcher/run.py -- stands in for osascript in a test build of the launcher: records in
         ./dialog.out how it was started, then does what ./dialog.mode says (hang, fail, wait as long as
         the script's "giving up after" says, or by default succeed) */
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

int main(int argc, char **argv, char **envp) {
    char mode[16] = "", fds[600] = "";
    struct stat null, st;
    struct sigaction pipe_action;
    sigset_t mask;
    FILE *f;
    int i;
    stat("/dev/null", &null);
    for (i = 0; i < 256; i++) {
        if (fstat(i, &st) != 0) continue;
        snprintf(fds + strlen(fds), sizeof fds - strlen(fds), "%d%s ", i, st.st_rdev == null.st_rdev ? ":null" : "");
    }
    f = fopen("dialog.new", "w");
    if (!f) return 9;
    fprintf(f, "pid=%d\nfds=%s\n", (int)getpid(), fds);
    for (i = 0; i < argc; i++) fprintf(f, "argv=%s\n", argv[i]);
    for (i = 0; envp[i]; i++) fprintf(f, "envp=%s\n", envp[i]);
    sigaction(SIGPIPE, NULL, &pipe_action);
    sigprocmask(SIG_BLOCK, NULL, &mask);
    fprintf(f, "signals=%s\n", pipe_action.sa_handler == SIG_DFL && !sigismember(&mask, SIGUSR1) ? "default" : "changed");
    fclose(f);
    rename("dialog.new", "dialog.out");
    printf("noise on stdout\n");
    fflush(stdout);
    fprintf(stderr, "noise on stderr\n");
    if ((f = fopen("dialog.mode", "r"))) {
        if (!fgets(mode, sizeof mode, f)) mode[0] = '\0';
        fclose(f);
    }
    if (strcmp(mode, "hang") == 0) for (;;) pause();
    if (strcmp(mode, "wait") == 0) {
        const char *limit = argc > 2 ? strstr(argv[2], " giving up after ") : NULL;
        if (!limit) for (;;) pause();
        sleep((unsigned)atoi(limit + strlen(" giving up after ")));
    }
    return strcmp(mode, "fail") == 0;
}
