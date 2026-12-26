// spec: electron/runtime-support/provisional/receipt-schema.json -- its rules for a launch that need nothing but the
//       receipt, the content and what the runtime measured. EHAcceptConfigurations is another, and webkit is the loader's:
//       EHReceiptWebKit and requirements.json each have a floor. PROVISIONAL, as the schema is
#ifndef EHLAUNCH_H
#define EHLAUNCH_H
#include "EHReceipt.h"

// Each returns 1, or 0 with a reason that starts with the rule's id. What couldn't be read is NULL, and refuses.

typedef struct { const char *node, *osRelease, *systemVersion; } EHMeasured;
int EHLaunchPresented(const EHContent *content, const EHReceipt *receipt, const EHMeasured *real, char *why, size_t size);
// Whether NODE, the running one, has another major than the original's or than the one that the app was converted for goes
// to DIFFERS, for the observation. It refuses a strict app only.
int EHLaunchNode(const EHReceipt *receipt, const char *node, int *differs, char *why, size_t size);
// PRODUCT is "system", or a Mavergreen product with its VERSION. NAPI and MODULES are the running Node's.
int EHLaunchAddons(const EHReceipt *receipt, int64_t napi, int64_t modules, const char *product, const char *version, char *why, size_t size);
// WORSE gets a list of {"before", "entry", "now"}, by entry, each for an observation, for EHJSONFree: NOW is null where the
// content's entry doesn't cover the app's version. It is NULL without memory, which refuses. It refuses a strict app only.
int EHLaunchStatuses(const EHContent *content, const EHReceipt *receipt, EHJSON **worse, char *why, size_t size);
#endif
