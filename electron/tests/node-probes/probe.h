// The app under test: Node on the main thread of an AppKit process, as the runtime will have it. probe.m has the app and the
// ending of plan § 2, which the runtime does not have yet; cases.m has a function for each probe.
#ifndef NODE_PROBES_PROBE_H
#define NODE_PROBES_PROBE_H

#import <Cocoa/Cocoa.h>
#include "../../runtime/node/EHNodeHost.h"
#include "clock.h"

// The two builds of EHNodeHost.cc in this library, which differ in EH_NODE_PROBE_DEFAULT_MODE_ONLY alone
typedef struct {
    const char *pump;       // the modes its pump is in, by the marker in the object itself: "common" or "default"
    void *(*create)(const EHNodeFacts *, int, char **, const EHNodeKept *, EHNodeCallbacks, char **);
    int (*run)(void *, const char *, void *);
    void (*event)(void *, const char *, CFTypeRef);
    int (*request)(void *, const char *, CFTypeRef, CFTypeRef *, char **);
    int (*depth)(void *);
    void (*wake)(void *);
    int (*stop)(void *);
    void (*end)(void *, int) __attribute__((noreturn));
    EHNodeCounts (*counts)(void *);
} ProbeHost;
extern const ProbeHost probeCommon, probePlanted;   // hosts.m, compiled once for each
extern const ProbeHost *host;           // the one in use
extern void *node;                      // NULL without Node

// What the command line said
extern NSString *caseName, *directory;
extern double zero;                     // ms; every time in a report counts from it
extern BOOL windowless;                 // a run loop and Node only, for a test on a machine someone uses
NSString *option(NSString *name);       // the value after --NAME, or nil

// Times
static inline id ms(double t) { return @((long long)floor(t - zero)); }
void after(double milliseconds, void (^work)(void));    // on the main thread, once, in the common modes

// What outlives a crash: a line at once, "TIME NAME VALUE"
void note(NSString *name, NSString *value);
// Writes the reports, and ends as a clean app does
void finish(NSArray *reports);

// Node. Both only with no JavaScript on the stack
void tell(NSString *event, id payload);
id ask(NSString *method, id payload);   // nil, and a note, if it threw
extern NSMutableDictionary *given;      // what JavaScript handed over by host.post('result', {name, value})
extern void (^onDone)(void);            // when it posts 'done'

// The window, and views of WebKit's
@interface ProbeView : NSView
@end
extern NSWindow *window;
extern NSMutableArray *views;
extern BOOL promptWaiting, exitInDelegate;
extern NSInteger pagesLoaded;
extern void (^onKey)(NSEvent *);
void openWindow(void);
id openView(NSRect frame, NSString *html);
void closeView(id view);
BOOL spinUntil(double milliseconds, BOOL (^done)(void));   // from a timer's callout only, never under JavaScript
NSDictionary *mappedWebKit(void);

// The endings
void quit(void);                        // the JavaScript sequence, then the ending, whatever asked for it
void holdQuit(void);                    // the dialog of term_twice

// cases.m
void (^caseNamed(NSString *name))(void);
long long mallocKB(void);               // what is in use, of all of malloc's zones
extern int pagesOpen;                   // N4's, of those that come and go

#endif
