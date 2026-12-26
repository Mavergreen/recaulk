// spec: electron/content/schemas/receipt-schema.json, `entry`, `requirements.node` and `files.load_before`; grammar.md "The
//       C++ runtime" -- what the core asks before it runs the app's main script, and before Node opens an addon
#ifndef EHADDON_H
#define EHADDON_H
#include "EHReceipt.h"

#include <limits.h>

// RESOURCES is as in EHReceiptOpen, for both.

// PAYLOAD gets the directory that is the app's path, and MAIN the script that starts it, by the receipt's `entry` alone.
// Electron looks for `app` before `app.asar`. Nothing here does: `app` may be a link to another archive's directory.
// 1, or 0 with WHY: MAIN isn't there, isn't a file, or is a link to another.
int EHEntry(const EHReceipt *receipt, const char *resources, char payload[PATH_MAX], char main[PATH_MAX], char *why, size_t size);

typedef enum {
    // In either mode. The core writes the observation requirement-refused with REQUIREMENT, and doesn't call Node's process.dlopen.
    // It throws an Error with WHY and the code ERR_DLOPEN_FAILED, as Node would, because an app may catch that and go on.
    EHAddonRefused,
    // The core calls Node's process.dlopen.
    EHAddonReady,
    // So it does here, which fails and says why: there is no such file, or it has no x86_64 image. An app may try its arm64
    // addon first. It is no requirement of the app's that isn't met, so nothing is observed.
    EHAddonNodeFails
} EHAddonAnswer;

// The core calls it each time before process.dlopen. It makes PATH absolute first, as path.resolve does, gives Node that
// one too, and refuses here what isn't.
//   - A file with an x86_64 image, or of which that can't be told, must have a record in the receipt. Without one, conversion
//     never saw it. EHAddonNodeFails is only for what dyld says that it can't open, so nothing without a record gets by as that.
//   - One that has no cxx_runtime must load no C++ library, and nor must any library of the bundle that it loads.
//   - The images that files.load_before has for it are opened, for all to see: such an addon finds their symbols by a flat
//     lookup, which doesn't look in an image that was opened with RTLD_LOCAL. None is opened unless each is there and can be
//     read. But if dyld then refuses one, those before it stay open, and another addon may find their symbols.
// It doesn't open the addon. A module may register itself when it is opened, and Node must be waiting for that.
// platform: dyld takes a file of the same name in DYLD_LIBRARY_PATH before the one that it is given (measured on 10.9.5). Who
//           starts the app with that set can have Node open another file than this looked at
// REQUIREMENT is `cxx-runtime` if it is refused for a C++ library that the receipt doesn't have, and `addon` if for anything else.
// It isn't to free, and is NULL if it isn't refused.
EHAddonAnswer EHAddonPrepare(const EHReceipt *receipt, const char *resources, const char *path, const char **requirement, char *why, size_t size);
#endif
