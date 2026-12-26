// spec: electron/runtime-support/provisional/receipt-schema.json -- its rules for a launch. PROVISIONAL, as the schema is
//
// A receipt that EHReceiptOpenFor reads has been held to every rule for reading it, and to none of these. The loader must
// make every one of these checks, before any of the app's code runs, and go on only if each returns 1. The library can't
// tell when one was left out.
//   webkit           the loader's own: the WebKit that is installed is at least EHReceiptWebKit, and at least the floor in
//                    EHContentRequirements; one that can't be ordered refuses
//   presented        EHLaunchPresented
//   node             EHLaunchNode
//   addons           EHLaunchAddons
//   statuses         EHLaunchStatuses
//   configurations   EHAcceptConfigurations, in EHAccept.h
// The rule creations is for the engine, at each creation, call and switch: the rest of EHAccept.h.
#ifndef EHLAUNCH_H
#define EHLAUNCH_H
#include "EHReceipt.h"

// Each returns 1, or 0 with a reason that starts with the rule's id. What couldn't be read is NULL, and refuses. WHY may be
// NULL; DIFFERS and WORSE may not.

typedef struct { const char *node, *osRelease, *systemVersion; } EHMeasured;
int EHLaunchPresented(const EHContent *content, const EHReceipt *receipt, const EHMeasured *real, char *why, size_t size);
// Whether NODE, the running one, has another major than the original's or than the one that the app was converted for goes
// to DIFFERS, for the observation. Such a Node refuses a strict app only. One whose version couldn't be read refuses an app
// in either mode, and then DIFFERS is 0.
int EHLaunchNode(const EHReceipt *receipt, const char *node, int *differs, char *why, size_t size);
// PRODUCT is "system", or a Mavergreen product with its VERSION. NAPI and MODULES are the running Node's,
// and 0 for one that couldn't be read.
int EHLaunchAddons(const EHReceipt *receipt, int64_t napi, int64_t modules, const char *product, const char *version, char *why, size_t size);
// WORSE gets a list of {"before", "entry", "now"}, by entry, each for an observation: NOW is null where the content's entry
// doesn't cover the app's version. An empty list means that nothing got worse. It is set also where this refuses, and is the
// caller's, for EHJSONFree. It is NULL without memory, which refuses either mode; an entry that got worse, a strict app only.
int EHLaunchStatuses(const EHContent *content, const EHReceipt *receipt, EHJSON **worse, char *why, size_t size);
#endif
