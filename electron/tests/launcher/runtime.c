/* spec: electron/tests/launcher/run.py -- stand-ins for the Electron runtime, one per build of this file. Each records
         in $LAUNCHER_TEST_OUT that its code ran, as WHO, and the usable one what the launcher handed it */
#include <crt_externs.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static void record(const char *key, const char *value) {
    const char *path = getenv("LAUNCHER_TEST_OUT");
    FILE *f = path ? fopen(path, "a") : NULL;
    if (!f) return;
    fprintf(f, "%s=%s\n", key, value);
    fclose(f);
}

__attribute__((constructor)) static void loaded(void) { record("loaded", WHO); }

#ifdef NO_ENTRY
/* a library that is not the runtime, and would change how the process ends if exit(3) ran */
static void __attribute__((destructor)) unloaded(void) { _exit(1); }
#else
int recaulk_electron_main(int argc, char **argv, char **envp) {
    char text[64];
    const char *status = getenv("LAUNCHER_TEST_STATUS");
    struct sigaction pipe_action;
    sigset_t mask;
    int i;
#ifdef MISSING_SYMBOL
    extern int recaulk_test_symbol_nobody_defines(void);
    if (recaulk_test_symbol_nobody_defines()) return 1;
#endif
    /* before record(), whose fopen could take a closed descriptor's number */
    for (i = 0, text[0] = '\0'; i < 3; i++) strcat(text, fcntl(i, F_GETFD) == -1 ? "closed " : "open ");
    record("stdio", text);
    record("entered", WHO);
    snprintf(text, sizeof text, "%d", argc);
    record("argc", text);
    for (i = 0; i < argc; i++) record("argv", argv[i]);
    record("argv-end", argv[argc] ? "missing" : "null");
    record("argv-same", argv == *_NSGetArgv() ? "yes" : "no");
    for (i = 0; envp[i]; i++) record("envp", envp[i]);
    record("envp-same", envp == *_NSGetEnviron() ? "yes" : "no");
    record("scope", dlsym(RTLD_DEFAULT, "recaulk_electron_main") ? "global" : "local");
    record("main-thread", pthread_main_np() ? "yes" : "no");
    sigaction(SIGPIPE, NULL, &pipe_action);
    record("sigpipe", pipe_action.sa_handler == SIG_DFL ? "default" : "changed");
    sigprocmask(SIG_BLOCK, NULL, &mask);
    record("sigusr1", sigismember(&mask, SIGUSR1) ? "blocked" : "open");
    return status ? atoi(status) : 0;
}
#endif
