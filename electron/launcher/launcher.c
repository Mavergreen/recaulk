/* spec: electron/launcher/README.md -- the executable of every converted app: it finds the Electron runtime, calls it
         in this process, and says so when it can't. Its bytes are published once, in I = 1, and copied into every
         app, so nothing here can be fixed later: every rule it keeps is in that file, and every one is tested */
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <sysexits.h>
#include <syslog.h>
#include <unistd.h>

/* spec: build/build-electron-launcher.sh --test-variant -- only a test build defines RECAULK_LAUNCHER_TEST, and
         tests/electron-launcher.sh holds the strings of the published bytes to an exact list */
#ifdef RECAULK_LAUNCHER_TEST
#include "launcher-test-settings.h"
#else
#define INSTALLED_RUNTIME "/usr/local/mavergreen/recaulk/libexec/electron/runtime.dylib"
#define DIALOG_PROGRAM "/usr/bin/osascript"
#define DIALOG_SECONDS 300
#define STDERR_SECONDS 5
#endif

#define SENTENCE "This app needs Recaulk's Electron runtime. Install Recaulk, then open the app again."

typedef int (*electron_main)(int argc, char **argv, char **envp);

enum outcome { NOT_LOADED, LOADED_UNUSABLE, FOUND };

static char tried[2 * PATH_MAX + 8192];

static void note(const char *path, const char *why) {
    size_t used = strlen(tried);
    snprintf(tried + used, sizeof tried - used, "%s%s: %.3000s", used ? "; " : "", path, why ? why : "unknown error");
}

static char *parent(char *path) {
    char *slash = strrchr(path, '/');
    if (!slash) return NULL;
    *slash = '\0';
    return slash + 1;
}

static int is_named(const char *name, const char *want) { return name && strcasecmp(name, want) == 0; }

static int beside_app(char *runtime, size_t size) {
    static char unresolved[PATH_MAX], app[PATH_MAX];
    uint32_t room = sizeof unresolved;
    const char *name, *suffix;
    if (_NSGetExecutablePath(unresolved, &room) != 0 || !realpath(unresolved, app)) return 0;
    if (!parent(app) || !is_named(parent(app), "MacOS") || !is_named(parent(app), "Contents")) return 0;
    name = parent(app);
    suffix = name ? strrchr(name, '.') : NULL;
    if (!is_named(suffix, ".app")) return 0;
    return snprintf(runtime, size, "%s/recaulk-electron/runtime.dylib", app) < (int)size;
}

static int same_file(const char *a, const char *b) {
    struct stat one, other;
    if (strcmp(a, b) == 0) return 1;
    return stat(a, &one) == 0 && stat(b, &other) == 0 && one.st_dev == other.st_dev && one.st_ino == other.st_ino;
}

static enum outcome find_entry(const char *path, electron_main *entry) {
    struct stat st;
    Dl_info from;
    void *image, *symbol;
    if (stat(path, &st) != 0) {
        note(path, strerror(errno));
        return NOT_LOADED;
    }
    /* platform: dlopen of a FIFO waits for a writer */
    if (!S_ISREG(st.st_mode)) {
        note(path, "not a regular file");
        return NOT_LOADED;
    }
    image = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!image) {
        note(path, dlerror());
        return NOT_LOADED;
    }
    symbol = dlsym(image, "recaulk_electron_main");
    if (!symbol) {
        note(path, dlerror());
        return LOADED_UNUSABLE;
    }
    /* platform: 10.9's dyld tries DYLD_LIBRARY_PATH/runtime.dylib before the absolute path dlopen was given */
    if (!dladdr(symbol, &from) || !same_file(from.dli_fname, path)) {
        note(path, "another file was loaded in its place");
        return LOADED_UNUSABLE;
    }
    *entry = (electron_main)symbol;
    return FOUND;
}

static volatile sig_atomic_t rang, giving_up;
static volatile pid_t dialog;

static void on_alarm(int sig) {
    (void)sig;
    rang = 1;
    if (!giving_up) return;
    if (dialog > 0) kill(dialog, SIGKILL);
    _exit(EX_CONFIG);
}

static void prepare_signals(void) {
    struct sigaction alarmed;
    sigset_t none;
    /* a stderr nobody reads must not kill the launcher before it logs */
    signal(SIGPIPE, SIG_IGN);
    memset(&alarmed, 0, sizeof alarmed);
    alarmed.sa_handler = on_alarm;
    sigaction(SIGALRM, &alarmed, NULL);
    sigemptyset(&none);
    sigprocmask(SIG_SETMASK, &none, NULL);
}

/* It rings every second once SECONDS are up, so a ring just before a blocking call is not the only one. */
static void ring_after(int seconds) {
    struct itimerval timer;
    timer.it_value.tv_sec = seconds;
    timer.it_interval.tv_sec = 1;
    timer.it_value.tv_usec = timer.it_interval.tv_usec = 0;
    setitimer(ITIMER_REAL, &timer, NULL);
}

static void write_stderr(const char *line, size_t left) {
    ssize_t n;
    ring_after(STDERR_SECONDS);
    while (left > 0 && !rang && (n = write(STDERR_FILENO, line, left)) > 0) {
        line += n;
        left -= (size_t)n;
    }
}

static void show_dialog(void) {
    static char program[] = DIALOG_PROGRAM, flag[] = "-e",
        script[] = "display dialog \"" SENTENCE "\" buttons {\"OK\"} default button 1 with icon stop",
        path[] = "PATH=/usr/bin:/bin:/usr/sbin:/sbin";
    char *argv[] = {program, flag, script, NULL}, *envp[] = {path, NULL};
    posix_spawn_file_actions_t files;
    posix_spawnattr_t attr;
    sigset_t none, all;
    pid_t pid;
    int fd;
    sigemptyset(&none);
    sigfillset(&all);
    if (posix_spawn_file_actions_init(&files) != 0 || posix_spawnattr_init(&attr) != 0) return;
    for (fd = STDIN_FILENO; fd <= STDERR_FILENO; fd++)
        posix_spawn_file_actions_addopen(&files, fd, "/dev/null", O_RDWR, 0);
    posix_spawnattr_setsigmask(&attr, &none);
    posix_spawnattr_setsigdefault(&attr, &all);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT);
    if (posix_spawn(&pid, DIALOG_PROGRAM, &files, &attr, argv, envp) != 0) return;
    dialog = pid;
    while (waitpid(pid, NULL, 0) == -1 && errno == EINTR) {}
}

static void refuse(void) {
    static char line[sizeof tried + 64];
    char *c;
    int length = snprintf(line, sizeof line - 1, "recaulk-electron: no usable runtime: %s", tried);
    if (length > (int)sizeof line - 2) length = sizeof line - 2;
    for (c = line; *c; c++)
        if ((unsigned char)*c < ' ' || *c == 0x7f) *c = ' ';
    prepare_signals();
    line[length] = '\n';
    write_stderr(line, (size_t)length + 1);
    line[length] = '\0';
    ring_after(DIALOG_SECONDS);
    giving_up = 1;
    syslog(LOG_USER | LOG_ERR, "%s", line);
    show_dialog();
    /* a library that loaded without being the runtime gets no say in how this process ends */
    _exit(EX_CONFIG);
}

int main(int argc, char **argv, char **envp) {
    static char beside[PATH_MAX];
    electron_main entry = NULL;
    enum outcome found = NOT_LOADED;
    if (beside_app(beside, sizeof beside)) found = find_entry(beside, &entry);
    if (found == NOT_LOADED) found = find_entry(INSTALLED_RUNTIME, &entry);
    if (found != FOUND) refuse();
    return entry(argc, argv, envp);
}
