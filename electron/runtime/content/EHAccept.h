// spec: electron/content/grammar.md "The recorded set" -- whether the app may do what it is about to do. It accepts only
//       what an enforced class takes and the receipt has, and refuses whatever it cannot tell. The C of contentlib.py's
//       and defaultslib.py's checks of the runtime, which are the reference
#ifndef EHACCEPT_H
#define EHACCEPT_H
#include "EHReceipt.h"

// The receipt's app-wide records, and what the app has done since. For one thread. CONTENT and RECEIPT must outlive it.
typedef struct EHAppState EHAppState;
EHAppState *EHAppStateMake(const EHContent *content, const EHReceipt *receipt);     // NULL: either is, or no memory
void EHAppStateFree(EHAppState *app);
const EHReceipt *EHAppStateReceipt(const EHAppState *app);

// Named storage requires an explicit persist constraint in the chosen class, or for a standalone
// session (NULL classId), in an enforced class used by this app.
int EHAllowsPersistentPartition(const EHAppState *app, const char *classId);

// Each returns 1, or 0 with a reason that names the preference, switch, scheme or record.
//
// CREATION has exactly these keys:
//   kind      as in grammar.md "A class record"
//   handlers  {"navigation", "permission", "window_open"}: whether the app has each, now
//   explicit  the preferences the app gave, by name, without `session` and `preload`. undefined is null, or left out
//   store     the name of the `session` object it gave, "" for the default one; null for none; false for one from neither
//             fromPartition nor the default, which refuses
//   preload   the real path of the preload relative to the payload's parent, as in "app.asar/p.js": what
//             EHPayloadPath, in EHDisk.h, writes, which needn't be composed; null for none; "" for one that is not
//             absolute, which Electron ignores; false for one outside the payload, or not there, which refuses
//   decided   of a <webview>, the names in `explicit` that the table decided and not the app or its page, sorted; else []
//   opener    null; or, of a window-open, {"creation": the opener's, "features": what the page asked for, "hooks": {hook:
//             {"explicit", "store", "preload"}}, "link": whether it was a link}. Then the preferences are worked out from
//             these, and the four above are {}, null, null and []. A hook's null leaves what was there
// On success EFFECTIVE is every preference it is to be made with, for EHJSONFree: `partition` is the store's name, and
// one that could not be read is left out. WHY is then empty, or says the same as EHAcceptNames.
int EHAcceptCreation(EHAppState *app, const EHJSON *creation, char classId[64], EHJSON **effective, char *why, size_t size);
// The preferences and records that the last EHAcceptCreation refused for or, after one that it accepted, that the matching
// records lack: a list of names, for an observation. It is empty where the reason is another. Until the next one; not to free.
// It has at most 320 names, and does not say that it left some out. It is NULL before the first creation, and where there
// was no memory for it. That creation was refused, whatever the reason.
const EHJSON *EHAcceptNames(const EHAppState *app);
// Before the call takes effect. NAME is remote_package; scheme_privileges, with ITEM the scheme's whole list as the
// receipt writes it; session_preloads, with ITEM its type or null; or enable_sandbox, which is always allowed.
int EHAcceptAppUse(EHAppState *app, const char *name, const EHJSON *item, char *why, size_t size);
// AWK-19: 1 only when ITEM exactly matches the whole privilege bundle Aqua WebKit grants by default to a
// setURLSchemeHandler: scheme (no fewer, so no silent extra privilege, and no unmeasured/unsupported privilege).
// Does not change I1-C0 enforcement.
int EHSchemePrivilegesMatchWK(const char *item);
// Before appendSwitch and appendArgument take effect, with the text that String() makes. VALUE is NULL for undefined.
// What they allow counts as done, and an argument that is a switch counts as that switch.
int EHAcceptSwitch(EHAppState *app, const char *name, const char *value, char *why, size_t size);
int EHAcceptArgument(EHAppState *app, const char *argument, char *why, size_t size);

// spec: receipt-schema.json, rule configurations -- before any of the app's code: whether each recorded creation falls in a
//       class that CONTENT enforces. The reason starts with "configurations: ", and an app is refused in either mode.
//       It stops at the first creation that no class takes. The observation configuration-refused is then of KIND, its kind,
//       with the reason no-class, the attribute null, and PREFERENCES as it is: the names, sorted, of the content's preferences
//       that it was refused for, in any of its combinations of values. That is [] only if it was for none, as where no class has
//       the kind. KIND is the receipt's, and not to free; PREFERENCES is the caller's, for EHJSONFree.
//       Both are NULL otherwise: if this returns 1, or if there is no receipt or no memory, where no creation was refused and
//       there is no such observation. PREFERENCES alone is NULL if there was no memory for the list
int EHAcceptConfigurations(const EHContent *content, const EHReceipt *receipt, const char **kind, EHJSON **preferences, char *why, size_t size);

// The class alone, whatever is recorded, for diagnosis and never for a verdict: {"class", "decided", "effective",
// "names", "outcome", "unread"}. NULL: not a creation.
EHJSON *EHAcceptExplain(const EHAppState *app, const EHJSON *creation, char *why, size_t size);
#endif
