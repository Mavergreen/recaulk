// spec: electron/launcher/README.md "Starting it" -- runtime.dylib: it refuses what must not run, before any code of the
//       app's or of WebKit's, and then opens the core. It links libSystem and CoreFoundation, and never WebKit or AppKit
#ifndef LOADER_H
#define LOADER_H
#include "EHLaunch.h"
#include "EHAccept.h"
#include "EHNodeFacts.h"
#include "EHObserve.h"

#define EHCoreFile "core.dylib"     // beside runtime.dylib
#define EHCoreEntry "EHCoreMain"
// This is the system's WebKit. DYLD_FRAMEWORK_PATH could give the core another one, so the core compares it with the image
// that its WKWebView came from.
#define EHWebKitPlist "/System/Library/Frameworks/WebKit.framework/Versions/A/Resources/Info.plist"
#define EHSystemPlist "/System/Library/CoreServices/SystemVersion.plist"
#define EHNodePrefixes "/usr/local/mavergreen"      // node24 and the others are in it

// The frozen entry.
int recaulk_electron_main(int argc, char **argv, char **envp);
// What the loader found, for the core. All of it stays for as long as the process runs.
typedef struct {
    const EHReceipt *receipt;   // which was accepted. The core must not call EHAppStateMake with it: see launched
    // For EHObserveEvent. Its bundleId is the app's own CFBundleIdentifier, for EHStoreIdentifier too. Never ask the main bundle
    // for it: 10.9's has none in an app that was started through a link to its executable (measured, electron/tests/loader/run.py)
    EHRun run;
    const char *resources;      // as EHReceiptOpen takes it, for EHEntry, EHAddonPrepare and EHPayloadPath
    const EHNodeFacts *node;    // of the Node that was chosen, whose libnode the core is on
    // The core calls it once, just before the app's main script and after every check of its own that can refuse:
    //   - EHNodeImagesCheck, of the core itself with NODE
    //   - NODE's module version is the one that the core was built for
    //   - WKWebView and its _close are there by name, and WKWebView's image is the WebKit whose version RUN has
    //   - EHEntry
    //   - making the engine, which fails for one that has no scripts that it can read
    //   - Node's own start, which SNAPSHOT is known from
    // It writes that the app was launched, and what the loader found that didn't stop it: those lines say that the app went on,
    // so the loader can't write them. SNAPSHOT is whether Node started from its snapshot. It gives the app's state, which every
    // creation needs. The core must get it here and nowhere else: with one from EHAppStateMake, an app could run and no line
    // would say so. A second call gives the same, and writes nothing
    EHAppState *(*launched)(int snapshot);
} EHStart;
// The core's. What it returns is the process's status.
int EHCoreMain(int argc, char **argv, char **envp, const EHStart *start);

// The CFBundleVersion in a WebKit.framework's Info.plist. NULL: it can't be read, or isn't a version by its characters.
const char *EHWebKitVersionOf(const char *plist, char version[65]);
// How many switches the app was given that it must not start without, because they would be ignored: NAME is the first.
// OTHERS is how many more words look like switches. They stay the app's.
int EHSwitchesThatMatter(int argc, char **argv, char name[64], int *others);
#endif
