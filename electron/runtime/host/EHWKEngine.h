// The engine that draws pages with WKWebView, each in a process of its own.
//
// The wire forms of its payloads (EHIPCPayload+Wire.h), all JSON text. TEXT is clone.js's, as a string:
//   a message, or a question:   {"channel", "mode": "send" | "sendSync" | "invoke" | "to-host", "requestId", "args": TEXT of the list}
//   the answer to a question:   {"value": TEXT}. Anything else, and nil, makes the page's sendSync throw
//   pushMessage:                {"channel", "args": TEXT of the list}, or for an invoke {"requestId", "ok", "value"}: TEXT, or if ok
//                               is false the error's own text
//   evaluate:'s result          TEXT
// The runtime's own messages are __electron_heartbeat and __electron_audio_state, as WebKit1's page sends them.
#import "EHEngine.h"
#import "EHWKBridge.h"

@interface EHWKEngine : NSObject <EHEngine>
// nil without a bundle identifier, by which an app's stores are found, or if a script can't be read
+ (EHWKEngine *)engineWithBundleIdentifier:(NSString *)bundleId scripts:(NSString *)directory error:(NSError **)error;
// Its stores keep nothing. It has no scripts until readScripts:error: has given it some, and makes no view without them.
+ (EHWKEngine *)engineForTests;
- (BOOL)readScripts:(NSString *)directory error:(NSError **)error;
@property (readonly) EHWKSetup *setup;         // whoever makes the engine fills it in, before the first view
@end

// One partition's store. Its schemes and cookies are Task 10's and its downloads Task 11's: until then each refuses, or
// answers with nothing.
@interface EHWKStore : NSObject <EHEngineDataStore>
+ (EHWKStore *)storeWithNative:(WKWebsiteDataStore *)native;
@property (readonly) WKWebsiteDataStore *native;
@end
