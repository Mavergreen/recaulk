/* spec: electron/tests/launcher/run.py -- inserted into a test build of the launcher: a system log that never answers */
#include <syslog.h>
#include <unistd.h>

static void stuck(int priority, const char *message, ...) {
    (void)priority;
    (void)message;
    for (;;) pause();
}

__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *with, *what; } interposed[] = {
    {(const void *)stuck, (const void *)syslog}};
