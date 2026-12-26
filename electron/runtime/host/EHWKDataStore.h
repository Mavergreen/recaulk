// Where the new engine keeps what an app stores: one WebKit store for each app and partition, found again by an
// identifier made from their two names.
#ifndef EH_WK_DATA_STORE_H
#define EH_WK_DATA_STORE_H

#import <Foundation/Foundation.h>

// The identifier of the store of a partition ("" is the default one) of the app with this bundle identifier.
//
// NEVER CHANGE THE NAMESPACE OR THE FORM. The identifier is the only link between a user and what an app has stored, and
// it is written down nowhere else: a change to either gives every app an empty store, and leaves the old data behind
// with nothing to find it by.
//
// - Namespace: 779FED26-A9FB-4655-9750-95273E774CFB.
// - Form: a version 5 UUID (RFC 4122, SHA-1), whose name is the UTF-8 bytes of the bundle identifier, one zero byte, and
//   the UTF-8 bytes of the partition. Both are taken exactly as given: no folding of case, no Unicode normalization, no
//   trimming, and no path. Python: uuid.uuid5(NAMESPACE, bundle + "\0" + partition).
//
// nil, and so no store: a nil or empty bundle identifier, a nil partition, and either name if it holds a NUL, which could
// make two pairs of names one, or has no UTF-8 form (a surrogate without its other half), which would take a replacement
// that another name may hold too.
NSUUID *EHStoreIdentifier(NSString *bundleId, NSString *partition);

#endif
