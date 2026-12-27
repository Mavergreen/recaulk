// What the host asks before the app creates or uses anything. In the core this is EHAcceptance, which compares the app's
// receipt with what an enforced class allows; a host with none (EHApp.h acceptor) refuses all of these.
// Main thread only. A refusal sets the error, whose description is for the app.
#import <Foundation/Foundation.h>

@protocol EHAccepted <NSObject>
// Every preference to make it with: NSString, NSNumber, NSNull, NSArray and NSDictionary. `partition` is its session's name,
// and `preload` is relative to the payload's parent. Nothing else may decide either.
- (NSDictionary *)preferences;
@end

@protocol EHAcceptor <NSObject>
// spec: electron/runtime/content/EHAccept.h EHAcceptCreation -- which has CREATION's keys; but `creation` in its `opener` is what
//       this gave for the opener, so that a page's window is judged by what was accepted. Beside each `explicit`, a hook's too,
//       there may be `uncarried`: {preference: what it is}, as in {"zoomFactor": "a function"}, for what the app gave that JSON
//       can't hold. It never is in `explicit`, nor null there. nil: refused, and it isn't made.
- (id<EHAccepted>)acceptCreation:(NSDictionary *)creation error:(NSError **)error;
- (void)creationWasMade:(id<EHAccepted>)accepted;   // once the engine has made it

// Each before the call takes effect.
- (BOOL)acceptUse:(NSString *)name item:(id)item error:(NSError **)error;   // remote_package, scheme_privileges or enable_sandbox
- (BOOL)acceptSessionPreload:(NSString *)path type:(NSString *)type error:(NSError **)error;
// An accepted creation's own preload is no longer the file that was accepted, so the window keeps the text that it has. PATH is
// absolute, and may be missing by now.
- (void)preloadHasChanged:(NSString *)path;
- (BOOL)acceptPartition:(NSString *)partition error:(NSError **)error;
- (BOOL)acceptSessionPathWithError:(NSError **)error;
// NO: the host ends the app, after finishObservations.
- (BOOL)acceptSwitch:(NSString *)name value:(NSString *)value error:(NSError **)error;
- (BOOL)acceptArgument:(NSString *)argument error:(NSError **)error;
- (void)finishObservations;

@optional
// Something for the app's observations: electron/content/schemas/observation-schema.json has the kinds, each with its fields.
- (void)note:(NSString *)kind fields:(NSDictionary *)fields;

@optional   // only EHTestAcceptor has these. Without them the host refuses by itself
- (BOOL)goesOnWithout:(NSDictionary *)uncarried;    // what a use was given that JSON can't hold, by name, each with what it is
- (id)preloadOutsidePayload:(NSString *)path;       // what a creation has for one that isn't in the payload, or isn't there
@end
