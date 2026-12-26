// spec: electron/runtime-support/provisional/observation-schema.json -- what the runtime noted of an app, one line of JSON
//       each, in ~/Library/Logs/<bundle id>/drydock-electron/observations.jsonl. PROVISIONAL: Drydock hasn't agreed the schema
#ifndef EHOBSERVE_H
#define EHOBSERVE_H
#include "EHContent.h"

// Writes LINE, or returns -1 with the drop counted: the next line that can be written comes after one with that number.
// A line that the schema doesn't take is never written. It never stops the app. But it waits about a second for a process
// that holds the lock, once until the lock is free again, so the core calls it from a queue of its own and never from the
// main thread. An `entry-used`, or a `failure` that is `ignored`, that this process has written for
// the same entry already gives 0 and is not written again.
int EHObserve(const char *bundleId, const EHJSON *line);

// What every line of a run says. Only the runtime's own text may go in: the schema can't tell a wrong version from a right one.
typedef struct {
    const char *bundleId;
    const char *receipt;        // EHReceiptDigest's
    const char *build;          // Recaulk's release
    const char *webkit;         // NULL if it couldn't be read
    const char *node;           // NULL if none is in use yet; else MODULES is process.versions.modules
    int64_t modules;
    int mip;                    // -1 if that couldn't be told
} EHRun;

// One event: KIND, and the fields that the schema gives that kind. The rest stay unset.
typedef struct {
    const char *kind;
    const char *creation, *class, *reason;
    const char *attribute;      // may be any name that a page gave: one that the content lacks is written as null
    const char *record, *requirement, *entry;
    const char *status;         // NULL if the entry has none for the app's version
    const char *failure, *origin, *message;
    int64_t count;
    // May be all that EHAcceptNames gave: only the content's preferences among them are written, because the rest can be
    // names that the app made up. An `unrecorded` that has none left is no event, and gives 0
    const EHJSON *preferences;
    int refused;                // of launch-switches alone
} EHEvent;

// EHObserve, with the line made here. For a call that returns nothing, can't work and so only warns, the event is
// `failure` with the call's inventory id and `ignored`, in place of `entry-used`: one line for each such call and run.
int EHObserveEvent(const EHRun *run, const EHEvent *event);
#endif
