// What the loader calls when ELECTRON_RUN_AS_NODE asks a converted app for plain Node. It is in runasnode.137.dylib, which
// links libnode, libcxx22 and CoreFoundation, and nothing that draws.
#ifndef EH_RUN_AS_NODE_H
#define EH_RUN_AS_NODE_H

#include "../loader/EHNodeFacts.h"
#include "EHNodeFilter.h"

#ifdef __cplusplus
extern "C" {
#endif

// What Electron's Node knows of its app. Start from zeros: what isn't set is refused, or absent where that is said.
typedef struct {
    unsigned fuses;         // EHFuseRunAsNode must be among them
    const char *electron;   // process.versions.electron, from the receipt. NULL or empty: refused
    const char *chrome;     // process.versions.chrome. NULL or empty: absent
    const char *resources;  // process.resourcesPath, the app's Contents/Resources: code in it finds no module outside it.
                            // NULL, empty, or not a directory: refused, since that limit would go with it
} EHRunAsNodeSettings;

// Runs argv as Node would and returns the process's status, unless Node ends the process itself. A refusal is one line on
// stderr and 78, with no Node started and the environment as it was. facts are what EHNodeFactsRead gave for the libnode
// this library has loaded. Call it once, on the main thread, before any other thread exists: it calls EHNodeFilterEnvironment
// itself, so the loader must not.
int recaulk_run_as_node(int argc, char **argv, const EHNodeFacts *facts, const EHRunAsNodeSettings *settings);

#ifdef __cplusplus
}
#endif

#endif
