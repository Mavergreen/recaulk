// What the loader calls when ELECTRON_RUN_AS_NODE asks a converted app for plain Node. It is in runasnode.137.dylib, which
// links libnode, libcxx22 and CoreFoundation, and nothing that draws.
#ifndef EH_RUN_AS_NODE_H
#define EH_RUN_AS_NODE_H

#include "../loader/EHNodeFacts.h"

#ifdef __cplusplus
extern "C" {
#endif

// From the receipt's fuses. Zero is the strictest. The first two are EHNodeHost.h's EHNodeOptionsVariable and
// EHNodeInspect, with the same values
enum {
    EHFuseNodeOptions = 1 << 0,
    EHFuseInspect = 1 << 1,
    EHFuseRunAsNode = 1 << 2   // it is on, or Node mode wouldn't start; off, child_process.fork throws
};

// Runs argv as Node would and returns the process's status, unless Node ends the process itself. facts are what
// EHNodeFactsRead gave for the libnode this library has loaded. Call it once, on the main thread, before any other thread
// exists: it changes the environment.
int recaulk_run_as_node(int argc, char **argv, const EHNodeFacts *facts, unsigned fuses);

#ifdef __cplusplus
}
#endif

#endif
