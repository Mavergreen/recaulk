// spec: electron/runtime-support/provisional/receipt-schema.json -- its rules for reading, after its shape. PROVISIONAL
#ifndef EHRECEIPTRULES_H
#define EHRECEIPTRULES_H
#include "EHReceipt.h"

// The name of a FIELD of the schema's TYPE. tests/electron/provisional.sh finds each of these in the schema, so a name that
// changes there fails here.
#define F(type, field) field
static inline const EHJSON *EHAt(const EHJSON *object, const char *name) { return EHJSONMember(object, name); }
static inline const char *EHTextAt(const EHJSON *object, const char *name) { return EHJSONString(EHJSONMember(object, name)); }

#define EHReceiptPath "Contents/Resources/drydock-electron/receipt.json"
int EHFusesAre(const EHJSON *items, const char *version, char *why, size_t size);   // spec: contentlib.check_fuses, of a sorted set

// The first rule that RECEIPT breaks, whose shape is right. WHY starts with the rule's id.
int EHReceiptObeys(const EHReceipt *receipt, const EHContent *content, char *why, size_t size);
#endif
