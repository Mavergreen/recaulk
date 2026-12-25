// What the loader calls when ELECTRON_RUN_AS_NODE asks a converted app for plain Node. It is in runasnode.137.dylib, which
// links libnode, libcxx22 and CoreFoundation, and nothing that draws.
#ifndef EH_RUN_AS_NODE_H
#define EH_RUN_AS_NODE_H

#include "../loader/EHNodeFacts.h"

#ifdef __cplusplus
extern "C" {
#endif

// The receipt's fuses, for the app and for Node mode. A bit that isn't set is a fuse that is off, or that couldn't be read.
// The first two have the values of EHNodeHost.h's EHNodeOptionsVariable and EHNodeInspect, which these replace
enum {
    EHFuseNodeOptions = 1 << 0,   // off: NODE_OPTIONS and NODE_EXTRA_CA_CERTS are ignored
    EHFuseInspect = 1 << 1,       // off: nothing from outside opens Node's inspector. A program's own inspector.open()
                                  // does, as in Electron. Unlike Electron, Node mode then refuses --env-file and
                                  // --config-file, and the first even as the program's own argument unless "--" is before
    EHFuseRunAsNode = 1 << 2      // off: recaulk_run_as_node refuses
};

// What Electron's Node knows of its app. Start from zeros: what isn't set is refused, or absent where that is said.
typedef struct {
    unsigned fuses;
    const char *electron;   // process.versions.electron, from the receipt. NULL or empty: refused
    const char *chrome;     // process.versions.chrome. NULL or empty: absent
    const char *resources;  // process.resourcesPath, the app's Contents/Resources: code in it finds no module outside it.
                            // NULL, empty, or not a directory: refused, since that limit would go with it
} EHRunAsNodeSettings;

// Runs argv as Node would and returns the process's status, unless Node ends the process itself. A refusal is one line on
// stderr and 78, with no Node started and the environment as it was. facts are what EHNodeFactsRead gave for the libnode
// this library has loaded. Call it once, on the main thread, before any other thread exists: it changes the environment.
int recaulk_run_as_node(int argc, char **argv, const EHNodeFacts *facts, const EHRunAsNodeSettings *settings);

#ifdef __cplusplus
}
#endif

#endif
