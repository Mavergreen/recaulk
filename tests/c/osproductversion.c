/* sysctlbyname("kern.osproductversion") answers the macOS version, which 10.9's kernel has no sysctl for.
 *   osproductversion fixed     every case below, through whichever sysctlbyname the program was linked to
 *   osproductversion defect    10.9's own: the name is unknown (ENOENT); fails if it answers
 * The other cases are as 10.9's kernel answers its own read-only strings: measured on 10.9.5 with kern.osrelease. */
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/sysctl.h>
#include <sys/utsname.h>

static int failures;
#define CHECK(cond) do { if (!(cond)) { printf("FAIL line %d: %s\n", __LINE__, #cond); failures++; } } while (0)
#define NAME "kern.osproductversion"

int main(int argc, char **argv) {
    char buf[32];
    size_t len;
    int rc;
    if (argc > 1 && strcmp(argv[1], "defect") == 0) {
        len = sizeof buf;
        errno = 0;
        rc = sysctlbyname(NAME, buf, &len, NULL, 0);
        if (rc != -1 || errno != ENOENT) { printf("FAIL: 10.9's own answered rc=%d errno=%d\n", rc, errno); return 1; }
        /* what the fix imitates: 10.9's kernel on its own read-only string kern.osrelease */
        const char *r = "kern.osrelease";
        len = 0;
        CHECK(sysctlbyname(r, NULL, &len, NULL, 0) == 0 && len > 1);
        size_t whole = len;
        memset(buf, 'X', sizeof buf);
        len = whole - 1;
        CHECK(sysctlbyname(r, buf, &len, NULL, 0) == 0 && len == 0 && buf[0] == 'X');
        errno = 0;
        CHECK(sysctlbyname(r, NULL, NULL, "x", 2) == -1 && errno == EPERM);
        len = sizeof buf;
        errno = 0;
        CHECK(sysctlbyname(r, buf, &len, "x", 2) == -1 && errno == EPERM);
        errno = 0;
        CHECK(sysctlbyname(r, buf, NULL, NULL, 0) == -1 && errno == ENOMEM);
        CHECK(sysctlbyname(r, NULL, NULL, NULL, 0) == 0);
        if (failures) return 1;
        printf("ENOENT; kern.osrelease answers as imitated\n");
        return 0;
    }

    /* Bun's call: 31 bytes of a 32-byte buffer */
    memset(buf, 0, sizeof buf);
    len = sizeof buf - 1;
    errno = 1234;
    rc = sysctlbyname(NAME, buf, &len, NULL, 0);
    CHECK(rc == 0);
    CHECK(strcmp(buf, "10.9.5") == 0);
    CHECK(len == sizeof "10.9.5");
    CHECK(errno == 1234); /* a success leaves errno alone */

    /* the size alone */
    len = 0;
    rc = sysctlbyname(NAME, NULL, &len, NULL, 0);
    CHECK(rc == 0);
    CHECK(len == sizeof "10.9.5");

    /* platform: measured on 10.9.5 with kern.osrelease: a buffer too short for the string succeeds, copies
       nothing and reports a length of 0 */
    memset(buf, 'X', sizeof buf);
    len = 4;
    rc = sysctlbyname(NAME, buf, &len, NULL, 0);
    CHECK(rc == 0);
    CHECK(len == 0);
    CHECK(buf[0] == 'X');

    /* exactly long enough */
    memset(buf, 'X', sizeof buf);
    len = sizeof "10.9.5";
    rc = sysctlbyname(NAME, buf, &len, NULL, 0);
    CHECK(rc == 0);
    CHECK(len == sizeof "10.9.5");
    CHECK(memcmp(buf, "10.9.5", sizeof "10.9.5") == 0);

    /* platform: measured on 10.9.5 with kern.osrelease: a write is EPERM, with or without a read */
    errno = 0;
    CHECK(sysctlbyname(NAME, NULL, NULL, "10.15", 6) == -1 && errno == EPERM);
    len = sizeof buf;
    errno = 0;
    CHECK(sysctlbyname(NAME, buf, &len, "10.15", 6) == -1 && errno == EPERM);

    /* platform: measured on 10.9.5 with kern.osrelease: a buffer with no length is ENOMEM */
    errno = 0;
    CHECK(sysctlbyname(NAME, buf, NULL, NULL, 0) == -1 && errno == ENOMEM);
    /* ... and neither buffer nor length succeeds */
    CHECK(sysctlbyname(NAME, NULL, NULL, NULL, 0) == 0);

    /* every other name is the system's */
    struct utsname u;
    CHECK(uname(&u) == 0);
    memset(buf, 0, sizeof buf);
    len = sizeof buf;
    CHECK(sysctlbyname("kern.osrelease", buf, &len, NULL, 0) == 0);
    CHECK(strcmp(buf, u.release) == 0);
    errno = 0;
    len = sizeof buf;
    CHECK(sysctlbyname("kern.osproductversionx", buf, &len, NULL, 0) == -1 && errno == ENOENT);
    errno = 0;
    len = sizeof buf;
    CHECK(sysctlbyname("kern.osproductversio", buf, &len, NULL, 0) == -1 && errno == ENOENT);

    if (failures) return 1;
    printf("10.9.5\n");
    return 0;
}
