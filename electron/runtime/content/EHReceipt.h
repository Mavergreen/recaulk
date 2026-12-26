// spec: electron/content/grammar.md "The recorded set" -- what Drydock recorded of the app, read from its bundle.
//       PROVISIONAL: no schema of the receipt is agreed yet. Task 4B of the stage 2 plan proposes one to Drydock. Until
//       then this has only the fields that the acceptance reads, by the names in EHReceipt.c's one table, and refuses
//       every other. It has no WebKit floor, because none is defined
#ifndef EHRECEIPT_H
#define EHRECEIPT_H
#include "EHContent.h"

typedef struct EHReceipt EHReceipt;

// spec: Drydock's interfaces design, seam 3 -- RESOURCES is the bundle's Contents/Resources, and the receipt is
//       drydock-electron/receipt.json there, with its hash in receipt.json.sha256: 64 hexadecimal digits and a newline.
// Neither may link out of the bundle. CONTENT must outlive the receipt. NULL: refused, and WHY says what.
// A runtime calls this one, with the app's own executable as _NSGetExecutablePath names it, by whatever link or ".." it was
// started. The links to the executable are followed, and then Resources is the one beside its MacOS. So where Contents is a
// link to another app's, that app is meant, both its code and its receipt.
EHReceipt *EHReceiptOpenFor(const char *executable, const EHContent *content, char *why, size_t size);
// For a caller that has RESOURCES already. It must end in exactly "/Contents/Resources", in any letter case, and the bundle
// is what is left without that. Resources must not have been resolved, or a link out of the bundle can't be seen.
EHReceipt *EHReceiptOpen(const char *resources, const EHContent *content, char *why, size_t size);
EHReceipt *EHReceiptRead(const char *bytes, size_t length, const EHContent *content, char *why, size_t size);  // the file's text
const EHJSON *EHReceiptRoot(const EHReceipt *receipt);
const char *EHReceiptDigest(const EHReceipt *receipt);          // the SHA-256 of its text, for an observation
void EHReceiptFree(EHReceipt *receipt);

typedef enum { EHExplicit, EHDefault, EHUnresolved, EHEnforced } EHProvenance;
// VALUE is NULL where there is no such record, and EHJSONUnread for one that is wholly unresolved.
typedef struct { const EHJSON *value; EHProvenance from; } EHRecorded;

// Each is checked when the receipt is read, so there is nothing to refuse here.
const char *EHReceiptVersion(const EHReceipt *receipt);         // of Electron, and the defaults table has a row for it
EHRecorded EHReceiptApp(const EHReceipt *receipt, const char *name);    // an app-wide record
const EHJSON *EHReceiptCreations(const EHReceipt *receipt);     // each for the three below
const char *EHCreationKind(const EHJSON *creation);
const EHJSON *EHCreationValues(const EHJSON *creation);         // by preference, each for EHRecordedValue
EHRecorded EHRecordedValue(const EHJSON *record);
int EHIsFuse(const char *name);
// spec: electron/runtime-support/provisional/receipt-schema.json, bundle-id -- it becomes a directory's name, too
int EHIsBundleId(const char *id);
#endif
