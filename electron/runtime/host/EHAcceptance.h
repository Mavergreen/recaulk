// spec: electron/content/grammar.md "The recorded set" -- whether the app may do what it is about to do, for the host: the
//       checks of EHAccept.h, in the words of an app's developer, each refusal with its observation. Foundation only
#import <Foundation/Foundation.h>
#import "EHAcceptor.h"
#include "loader.h"

extern NSString *const EHAcceptanceErrorDomain;

// What the app was allowed to create. It is its own creation, whatever others are accepted before it is made.
@interface EHAcceptedCreation : NSObject <EHAccepted>
// Every preference to make it with, as the C library gave it: NSString, NSNumber, NSNull, NSArray and NSDictionary.
// `partition` is the store's name, and `preload` is relative to the payload's parent. Nothing else may decide either.
- (NSDictionary *)preferences;
@end

// For the main thread. On another, each of these refuses and nothing is written, and creationWasMade: does nothing.
// What can't be read, or for which there is no memory, is refused too. A refusal always sets the error: its description is for
// the app, and its failure reason is the C library's. There is no observation where none of the schema's reasons is true: for
// want of memory, for what only a mistake of the host's can give, and for a value that isn't JSON where no class looks at it.
@interface EHAcceptance : NSObject <EHAcceptor>
// STATE is what START's launched gave. nil: either is missing, or they are of two receipts.
+ (EHAcceptance *)acceptanceWithState:(EHAppState *)state start:(const EHStart *)start;

// CREATION is as in EHAcceptCreation, in the types that preferences has. Every hook of the app's that can change
// it has run: this is what is checked, and it is copied. nil: refused. It differs in two things:
// - Beside each `explicit`, a hook's too, there may be `uncarried`: {preference: what it is}, as in {"zoomFactor": "a function"},
//   for what the app gave that isn't JSON. The host makes it, so nothing that the app writes in `explicit` can pass for it.
//   Any in it refuses, and so does such a value in `explicit` itself. The error names each. Never leave one out, nor give null.
// - An opener's `creation` is the EHAcceptedCreation that its opener was made with, never a dictionary.
- (EHAcceptedCreation *)acceptCreation:(NSDictionary *)creation error:(NSError **)error;
// Once the engine has made it, because it can still fail to. It writes the class, and what the receipt didn't record, once
// for each ACCEPTED. One that was never made leaves no line.
- (void)creationWasMade:(EHAcceptedCreation *)accepted;

// remote_package; scheme_privileges, with ITEM a scheme's whole list; enable_sandbox. Before the call takes effect.
- (BOOL)acceptUse:(NSString *)name item:(id)item error:(NSError **)error;
// Of a session's preload script, before it is kept. PATH is absolute; TYPE is nil where the call has none.
// It may be anywhere, but one that isn't surely in the payload has a line, once for each PATH. The host asks this again when it
// reads the script: what was missing from the payload here can be a link out of it by then.
- (BOOL)acceptSessionPreload:(NSString *)path type:(NSString *)type error:(NSError **)error;
// For session.fromPartition, which throws the error.
- (BOOL)acceptPartition:(NSString *)partition error:(NSError **)error;
// For session.fromPath: always NO.
- (BOOL)acceptSessionPathWithError:(NSError **)error;
// Before appendSwitch and appendArgument take effect. VALUE is nil for undefined. NO: the caller must end the app, after
// finishObservations.
- (BOOL)acceptSwitch:(NSString *)name value:(NSString *)value error:(NSError **)error;
- (BOOL)acceptArgument:(NSString *)argument error:(NSError **)error;

// What the engine noted, by EHWKSetup's observe, or the host. An entry is one that a page named: only an id of the inventory has a line, and none
// whose status is full.
- (void)note:(NSString *)kind fields:(NSDictionary *)fields;

// The lines are written on a queue of their own, because writing one may wait. Before the app ends, this waits for those that
// are left, for 2 seconds at most each time that it is called. After that they may be lost, and the last one torn.
- (void)finishObservations;
@end
