// spec: electron/content/schemas/receipt-schema.json, `entry`, `requirements.node` and `files.load_before`; grammar.md "The
//       C++ runtime" -- what the core asks before it runs the app's main script, and before Node opens an addon
#ifndef EHADDON_H
#define EHADDON_H
#include "EHReceipt.h"

#include <limits.h>

// RESOURCES is as in EHReceiptOpen, for both. Each returns 1, or 0 with WHY.

// PAYLOAD gets the directory that is the app's path, and MAIN the script that starts it, by the receipt's `entry` alone.
// Electron looks for `app` before `app.asar`. Nothing here does: `app` may be a link to another archive's directory.
// Refused if MAIN isn't there, or is a link to another file.
int EHEntry(const EHReceipt *receipt, const char *resources, char payload[PATH_MAX], char main[PATH_MAX], char *why, size_t size);

// Call it each time before Node's own process.dlopen, with the path that Node is given, absolute. A 1 means that Node may open
// it. A 0 is a refusal in either mode, and the observation is requirement-refused with `addon`.
//   - The receipt must have a record of the addon. A file that conversion never saw isn't opened.
//   - One that has no cxx_runtime must load no C++ library, and nor must any library of the bundle that it loads.
//   - The images that files.load_before has for it are opened, for all to see: such an addon finds their symbols by a flat
//     lookup, which doesn't look in an image that was opened with RTLD_LOCAL.
// It doesn't open the addon. A module may register itself when it is opened, and Node must be waiting for that.
int EHAddonPrepare(const EHReceipt *receipt, const char *resources, const char *path, char *why, size_t size);
#endif
