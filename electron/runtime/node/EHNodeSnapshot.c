// The record is never parsed. This writes the one record that would vouch for the blob, and compares a line at a time, so
// that a wrong one can be told apart. No length or number in either file is ever used.
#include "EHNodeSnapshot.h"

#include <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

enum { kLargest = 64 << 20 };   // ten times what node24 makes
static const unsigned char kMagic[] = {0x19, 0xda, 0x43, 0x01};   // Node's src/env.h, SnapshotData::kMagic

static int open_file(const char *path, struct stat *info) {   // -1 with errno. A FIFO must not hold the launch
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0 || (fstat(fd, info) == 0 && S_ISREG(info->st_mode))) return fd;
    close(fd);
    errno = EFTYPE;
    return -1;
}

static size_t read_up_to(int fd, char *into, size_t most) {   // less at the end of the file, or after an error
    size_t have = 0;
    while (have < most) {
        ssize_t n = read(fd, into + have, most - have);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        have += (size_t)n;
    }
    return have;
}

// Whether RECORD goes on, from *AT, with exactly LINE; and moves past it.
static int next_is(const char *record, size_t length, size_t *at, const char *line) {
    size_t n = strlen(line);
    if (length - *at < n || memcmp(record + *at, line, n) != 0) return 0;
    *at += n;
    return 1;
}

static const char *judge(int fd, size_t size, const char *release, const char *record, size_t length, char **data) {
    char line[256];
    size_t at = 0;
    if (!next_is(record, length, &at, "mavergreen node snapshot 1\n")) return "its record is not one";
    int n = snprintf(line, sizeof line, "release %s\n", release);
    if (n < 0 || (size_t)n >= sizeof line || !next_is(record, length, &at, line))
        return "its record is of another release of node24";
    snprintf(line, sizeof line, "size %zu\n", size);
    if (size == 0 || size > kLargest || !next_is(record, length, &at, line)) return "its size is not what it should be";

    if (!(*data = malloc(size))) return "there is no memory for it";
    if (read_up_to(fd, *data, size) != size) return "it can't be read whole";
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(*data, (CC_LONG)size, digest);
    size_t end = (size_t)snprintf(line, sizeof line, "sha256 ");
    for (size_t i = 0; i < sizeof digest; i++) end += (size_t)snprintf(line + end, sizeof line - end, "%02x", digest[i]);
    snprintf(line + end, sizeof line - end, "\n");
    if (length - at != strlen(line)) return "its record is damaged";
    if (!next_is(record, length, &at, line)) return "its SHA-256 is not the recorded one";
    if (size < sizeof kMagic || memcmp(*data, kMagic, sizeof kMagic) != 0) return "it is not a Node snapshot";
    return NULL;
}

char *EHNodeSnapshotRead(const char *blob, const char *release, size_t *size, char *why, size_t why_size) {
    struct stat info, beside;
    char path[PATH_MAX], record[512], *data = NULL;
    *size = 0;
    int fd = open_file(blob, &info), with = -1, n;
    if (fd < 0) {
        snprintf(why, why_size, "it can't be read: %s", strerror(errno));
        return NULL;
    }
    n = snprintf(path, sizeof path, "%s.record", blob);
    if (n < 0 || (size_t)n >= sizeof path) errno = ENAMETOOLONG;
    else with = open_file(path, &beside);
    if (with < 0) {
        if (errno == ENOENT) snprintf(why, why_size, "it has no record beside it");
        else snprintf(why, why_size, "its record can't be read: %s", strerror(errno));
        close(fd);
        return NULL;
    }
    size_t length = read_up_to(with, record, sizeof record);
    const char *wrong = judge(fd, (size_t)info.st_size, release, record, length, &data);
    close(with);
    close(fd);
    if (!wrong) {
        *size = (size_t)info.st_size;
        return data;
    }
    snprintf(why, why_size, "%s", wrong);
    free(data);
    return NULL;
}
