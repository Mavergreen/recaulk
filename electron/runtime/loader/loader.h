// spec: electron/launcher/README.md "Starting it" -- runtime.dylib: it refuses what must not run, before any code of the
//       app's or of WebKit's, and then opens the core. It links libSystem and CoreFoundation, and never WebKit or AppKit
#ifndef LOADER_H
#define LOADER_H
#include "EHAccept.h"

#define EHCoreFile "core.dylib"     // beside runtime.dylib
#define EHCoreEntry "EHCoreMain"
// This is the system's WebKit. DYLD_FRAMEWORK_PATH could give the core another one, so the core compares it with the image
// that its WKWebView came from.
#define EHWebKitPlist "/System/Library/Frameworks/WebKit.framework/Versions/A/Resources/Info.plist"

// The frozen entry.
int recaulk_electron_main(int argc, char **argv, char **envp);
// The core's, with a receipt that was accepted. What it returns is the process's status. EHAppStateBundleId has the app's
// identifier; the main bundle may have none.
int EHCoreMain(int argc, char **argv, char **envp, EHAppState *app);

// The CFBundleVersion in a WebKit.framework's Info.plist. NULL: it can't be read, or isn't a version by its characters.
const char *EHWebKitVersionOf(const char *plist, char version[65]);
// Whether the app was given a switch that asks Chromium for protection or a route, which would be ignored: NAME is then the
// first. If not, OTHERS is how many more words look like switches. They stay the app's.
int EHSwitchThatMatters(int argc, char **argv, char name[64], int *others);
#endif
