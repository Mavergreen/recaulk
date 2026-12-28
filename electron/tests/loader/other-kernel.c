/* spec: electron/tests/loader/run.py -- inserted into the stand-in for the launcher: a Mac with another kernel */
#include <string.h>
#include <sys/utsname.h>

static int other(struct utsname *name) {
    memset(name, 0, sizeof *name);
    strcpy(name->release, "14.0.0");
    return 0;
}

__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *with, *what; } interposed[] = {
    {(const void *)other, (const void *)uname}};
