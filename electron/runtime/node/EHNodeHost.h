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

#ifdef __cplusplus
extern "C" {
#endif

typedef struct EHNodeHost EHNodeHost;
typedef struct {
    void *context;
    // post, call and callSync. id is 0 except for EHNodeAsyncCall. The first two only queue, and return EHNodeDone.
    // For EHNodeSyncCall: EHNodeDone sets *result, EHNodeFailed sets *error (malloc'd), EHNodeLate sets neither.
    // *result is retained. No exception may leave this function: V8's frames are below it.
    int (*command)(void *context, int kind, int64_t id, const char *method, CFTypeRef payload,
                   CFTypeRef *result, char **error);
    // No JavaScript is on the stack: the caller may empty its inbox. Returns how much the host still owes: commands
    // queued, calls not yet replied to, and inbox items left. Not called again from inside itself.
    int (*idle)(void *context);
    // Node is ending: flush, expire, close views, then return. From here on EHNodeEvent, EHNodeReply and EHNodeRequest do
    // nothing, and all of it, with Node's own ending, has 2 s.
    void (*exiting)(void *context, int code);
} EHNodeCallbacks;
enum { EHNodePost, EHNodeAsyncCall, EHNodeSyncCall };
enum { EHNodeDone = 0, EHNodeFailed = -1, EHNodeLate = 1 };
enum {                                        // from the receipt's fuses. Zero is the strictest
    EHNodeOptionsVariable = 1 << 0,           // the NODE_OPTIONS fuse is on
    EHNodeInspect         = 1 << 1            // the inspect fuse is on
};

// EHNodeFilter.c: what may reach Node from outside. It needs no Node, so the loader can hold it.

// Changes the real environment, removes the runtime's own seven EH_ names from it and, with the inspect fuse off, blocks SIGUSR1 on this thread. Call it before WebKit is
// loaded: loading that leaves 3 threads running on 10.9.5, and changing the environment beside threads isn't safe.
void EHNodeFilterEnvironment(unsigned flags);
// The arguments Node may parse, argv[0] first. out has room for argc pointers, and gets argv's own. Returns their count.
int EHNodeFilterArguments(int argc, char **argv, unsigned flags, char **out);
// The value of OPENSSL_CONF, SSL_CERT_FILE or SSL_CERT_DIR that EHNodeFilterEnvironment set aside, or NULL. It works in
// another image than the one that filtered: until the first call, the values wait in the environment.
const char *EHNodeFilterKept(const char *name);

// EHNodeHost.cc

// Starts Node, with argv the launcher's own. NULL and *error (malloc'd) if it can't. Once per process.
EHNodeHost *EHNodeHostCreate(const EHNodeFacts *, int argc, char **argv, unsigned flags, EHNodeCallbacks, char **error);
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
int EHNodeHostStop(EHNodeHost *);             // Node's exit events; its status
// The ending: exiting, then Node's own teardown and exit(code), or _exit(code) after 2 s. Doesn't return.
void EHNodeHostEnd(EHNodeHost *, int code) __attribute__((noreturn));

typedef struct {
    unsigned long turns;                      // times the run loop's thread was given to libuv
    unsigned long refused;                    // wakeups that came while it already had it
    unsigned long nested;                     // times uv_run was entered while it already ran: always 0, or the host is wrong
    double longest;                           // the longest turn, in seconds
} EHNodeCounts;
EHNodeCounts EHNodeHostCounts(EHNodeHost *);

#ifdef __cplusplus
}
#endif

#endif
