// Where the new engine keeps what an app stores: one WebKit store for each app and partition, found again by an
// identifier made from their two names.
#ifndef EH_WK_DATA_STORE_H
#define EH_WK_DATA_STORE_H

#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, EHPartitionKind) {
    EHPartitionInMemory = 0,   // its data ends with the app: it has no form, and must never get an identifier
    EHPartitionStored = 1,
};

// Which store Electron would give a partition, as the app wrote it. For a stored one, *form is what EHStoreIdentifier
// takes; for one in memory, *form is nil. Pass every partition through this: a form made any other way is another store,
// and what this answers may never change either.
//
// - nil, "" and a bare "persist:" are the default session, whose form is "".
// - "persist:" and a name are stored. The form is the whole string with its ASCII letters in lower case, so persist:Main and
//   persist:main are one store. No other letter changes, and nothing is normalized.
// - Anything else is in memory, "Persist:main" too: the prefix is matched exactly. Electron tells those apart by their exact
//   text, case included.
//
// Read in Electron's source, the same in 28.3.3 and 44.12.2: shell/browser/api/electron_api_session.cc,
// Session::FromPartition (28.3.3: 1257-1268; 44.12.2: 1749-1759), and shell/browser/electron_browser_context.cc,
// MakePartitionName, the name of the directory (28.3.3: 195-198 and 232-236; 44.12.2: 244-247 and 390-394).
EHPartitionKind EHPartitionForm(NSString *partition, NSString **form);

// The identifier of the store of a partition of the app with this bundle identifier. The partition is EHPartitionForm's
// form: "" for the default session, else the whole string, "persist:" included.
//
// NEVER CHANGE THE NAMESPACE OR THE FORM. The identifier is the only link between a user and what an app has stored, and
// it is written down nowhere else: a change to either gives every app an empty store, and leaves the old data behind
// with nothing to find it by.
//
// - Namespace: 779FED26-A9FB-4655-9750-95273E774CFB.
// - Form: a version 5 UUID (RFC 4122, SHA-1), whose name is the UTF-8 bytes of the bundle identifier, one zero byte, and
//   the UTF-8 bytes of the partition. Both are taken exactly as given: no folding of case, no Unicode normalization, no
//   trimming, and no path. Python: uuid.uuid5(NAMESPACE, bundle + "\0" + partition).
// - So an app whose bundle identifier changes, if only in the case of a letter, gets new, empty stores.
//
// nil, and so no store: a nil or empty bundle identifier, a nil partition (EHEngine.h's default session is "" here), and either name if it holds a NUL, which could
// make two pairs of names one, or has no UTF-8 form (a surrogate without its other half), which would take a replacement
// that another name may hold too.
NSUUID *EHStoreIdentifier(NSString *bundleId, NSString *partition);

#endif
