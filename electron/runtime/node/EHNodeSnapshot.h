// The startup snapshot, checked before Node sees a byte of it. Node trusts what it is given: it ends the process on a file
// that isn't a snapshot, and builds strings of whatever length a damaged one names.
//
// So whoever makes a snapshot also writes BLOB.record beside it, with record-snapshot.sh or as it does, and after the blob
// is in place. It is exactly these four lines, which depend on nothing in Node's own format:
//     mavergreen node snapshot 1
//     release 24.24.0-mavericks.15        the node24 that made it, as its embedding.json says
//     size 5945885                        the blob's, in bytes
//     sha256 <64 digits, 0-9a-f>          the whole blob's
// It keeps out damage and another release's snapshot. It is no defence against someone who can write both files.
#ifndef EH_NODE_SNAPSHOT_H
#define EH_NODE_SNAPSHOT_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// The blob, for the caller to free, if its record vouches for these very bytes and for RELEASE. Otherwise NULL, with the
// reason in WHY: start without one.
char *EHNodeSnapshotRead(const char *blob, const char *release, size_t *size, char *why, size_t why_size);

#ifdef __cplusplus
}
#endif

#endif
