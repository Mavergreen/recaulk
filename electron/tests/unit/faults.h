// platform: 10.9 writes a crash report, and may show a dialog, for a program that a fault or an uncaught exception ends, and
//       these programs run on somebody's Mac: each ends itself instead, and says where it was. An exec undoes this.
// spec: tests/no-crash-reports.sh -- which holds that each program here calls it first in its main
#import <Foundation/Foundation.h>
#include <execinfo.h>
#include <signal.h>
#include <unistd.h>

static void faultRaised(NSException *exception) {
    printf("FAIL: it raised %s\n%s\n", [[exception description] UTF8String],
           [[[exception callStackSymbols] componentsJoinedByString:@"\n"] UTF8String]);
    fflush(stdout);
    _exit(70);
}
static void faultAgain(int number) { (void)number; _exit(71); }
static void faultSignal(int number) {
    char said[] = "FAIL: it ended by signal 00\n";
    alarm(5);                       // saying where may wait for a lock that this thread holds
    for (int n = 1; n < NSIG; n++) if (n != SIGALRM) signal(n, faultAgain);
    said[sizeof said - 4] = '0' + number / 10;
    said[sizeof said - 3] = '0' + number % 10;
    write(STDOUT_FILENO, said, sizeof said - 1);
    void *frames[64];
    backtrace_symbols_fd(frames, backtrace(frames, 64), STDOUT_FILENO);
    _exit(71);
}
static void leaveNoCrashReport(void) {
    static const int numbers[] = {SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE, SIGABRT, SIGSYS};
    static char stack[65536];       // of its own, for a fault that is the stack's end
    stack_t other = {.ss_sp = stack, .ss_size = sizeof stack};
    struct sigaction action = {.sa_handler = faultSignal, .sa_flags = SA_ONSTACK};
    if (sigaltstack(&other, NULL)) _exit(3);
    for (size_t i = 0; i < sizeof numbers / sizeof *numbers; i++) if (sigaction(numbers[i], &action, NULL)) _exit(3);
    NSSetUncaughtExceptionHandler(faultRaised);
}
