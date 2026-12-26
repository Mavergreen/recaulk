// Node on the app's main thread, sharing it with the CFRunLoop, as the rest of the runtime sees it. Only EHNodeHost.cc
// includes Node's headers. Main thread only, except EHNodeWake.
//
// In JavaScript, the bootstrap is the body of `function (host, settings, require)`. host exists only there. require finds
// Node's own modules only: module.createRequire makes one for files.
//
//   host.post(method, payload)           queues a command; no reply ever comes
//   host.call(method, payload, id)       queues a command; exactly one receiver.reply(id, ...) comes, on a later turn
//   host.callSync(method, payload)       runs the command now and returns its value. Throws an Error with code
//                                        EH_HOST_ERROR if it failed, EH_LATE_REPLY if it returned without replying
//   host.receive(receiver)               once, before the app's entry
//   host.kept                            {name: value} of the variables set aside, for the child_process wrapper only:
//                                        this process must never set them again
//   host.loaded()                        once, when the entry has loaded or its failure has been reported
//   receiver.event(name, payload)
//   receiver.reply(id, error, value)     error: null, or the host's text, and then value is undefined
//   receiver.request(method, payload)    the return value is the answer. A throw is the error's text: message of an Error,
//                                        String() of anything else. A promise is logged, and its rejection taken
//
// Payloads and values cross as JSON would carry them. One that JSON can't encode is a TypeError, what a getter or toJSON
// throws comes through as it is, and nothing is sent either way. A command that gives nothing gives null. No text of an
// error is empty: it is "host call failed" then.
// Once Node's exit has begun, post and call do nothing, and callSync gives null.
#ifndef EH_NODE_HOST_H
#define EH_NODE_HOST_H

#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>
#include "../loader/EHNodeFacts.h"
#include "EHNodeFilter.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct EHNodeHost EHNodeHost;
// No exception may leave any of them. command has V8's frames below it, and there one ends the process or worse.
typedef struct {
    void *context;
    // post, call and callSync. id is 0 except for EHNodeAsyncCall. The first two only queue, and return EHNodeDone.
    // For EHNodeSyncCall: EHNodeDone sets *result, EHNodeFailed sets *error (malloc'd), EHNodeLate sets neither.
    // *result is retained.
    int (*command)(void *context, int kind, int64_t id, const char *method, CFTypeRef payload,
                   CFTypeRef *result, char **error);
    // No JavaScript is on the stack: the caller may empty its inbox. Returns how much the host still owes: commands
    // queued, calls not yet replied to, and inbox items left. It is called
    // - after every turn of Node's, so EHNodeWake brings it about, from any thread;
    // - before EHNodeEvent, EHNodeReply and an outermost EHNodeRequest return: a dialog opened here may open inside the
    //   AppKit or WebKit callback that made that call;
    // - by EHNodeHostRun while the app loads, at least every 0.25 s.
    // It is never called from inside itself. While it runs a dialog, Node goes on but idle does not come: what must arrive
    // under a dialog needs a run-loop source of the caller's own. Every item delivered may cost a turn of 4 ms, so a long
    // inbox must be emptied a part at a time.
    int (*idle)(void *context);
    // Node is ending: flush, expire, close views, then return. From here on EHNodeEvent, EHNodeReply and EHNodeRequest do
    // nothing, and all of it, with Node's own ending, has 2 s.
    void (*exiting)(void *context, int code);
} EHNodeCallbacks;
enum { EHNodePost, EHNodeAsyncCall, EHNodeSyncCall };
enum { EHNodeDone = 0, EHNodeFailed = -1, EHNodeLate = 1 };

// EHNodeHost.cc

// Starts Node, with argv the launcher's own, and the fuses that kept was filtered by. NULL and *error (malloc'd) if it
// can't, or if kept is not from EHNodeFilterApp. kept must last as long as the host. Once per process.
EHNodeHost *EHNodeHostCreate(const EHNodeFacts *, int argc, char **argv, const EHNodeKept *, EHNodeCallbacks, char **error);
// Runs the bootstrap, then pumps until the app's entry has loaded. settings: a CFDictionary, or NULL for an empty one.
// 0: loaded, or its failure was reported. -1: the bootstrap threw, and stderr says what
// 1: nothing is left that could finish it: libuv has nothing alive, and idle returned 0 on two passes running
int EHNodeHostRun(EHNodeHost *, const char *bootstrap, void *settings);
// Both only while EHNodeDepth is 0; otherwise they say so on stderr and do nothing. payload and value may be NULL.
void EHNodeEvent(EHNodeHost *, const char *name, CFTypeRef payload);
void EHNodeReply(EHNodeHost *, int64_t id, const char *error, CFTypeRef value);
// The app's answer now, whatever is on the stack. EHNodeDone sets *result (retained, or NULL for undefined and for a
// promise); EHNodeFailed sets *error (malloc'd). Either pointer may be NULL.
int EHNodeRequest(EHNodeHost *, const char *method, CFTypeRef payload, CFTypeRef *result, char **error);
// JavaScript frames the host is under. Until the bootstrap has called host.receive it is at least 1, so that events and
// replies wait for a receiver as they wait for the stack; idle is called once it drops to 0.
int EHNodeDepth(EHNodeHost *);
void EHNodeWake(EHNodeHost *);                // any thread: Node takes a turn, then idle is called
// Node's exit events; its status. Not bounded: a listener that never returns holds the app.
int EHNodeHostStop(EHNodeHost *);
// The ending: exiting, then Node's own teardown and exit(code), or _exit(code) after 2 s. Doesn't return.
void EHNodeHostEnd(EHNodeHost *, int code) __attribute__((noreturn));

typedef struct {
    unsigned long turns;                      // times the run loop's thread was given to libuv
    unsigned long refused;                    // wakeups that came while it already had it
    unsigned long nested;                     // times uv_run was entered while it already ran: always 0, or the host is wrong
    double longest;                           // the longest turn, in seconds
    double longestCPU;                        // the most CPU time this thread spent in one
} EHNodeCounts;
EHNodeCounts EHNodeHostCounts(EHNodeHost *);

#ifdef __cplusplus
}
#endif

#endif
