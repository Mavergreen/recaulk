// What the tests of WKWebView's engine share: an engine with the scripts that the program carries, and its payloads.
// spec: electron/runtime/host/EHWKEngine.h -- the wire forms
#import "engine_host.h"
#import "EHWKEngine.h"
#import "EHIPCPayload+Wire.h"

NSString *carried(NSString *section);           // a file that the program carries; nil: none by this name
NSString *wkScripts(void);                      // a directory with the runtime's scripts
EHWKEngine *wkTestEngine(void);                 // of Electron 44.12.2
NSDictionary *wireOf(EHIPCPayload *payload);
// The first argument of a message on this channel, or of a question; nil: another's
id firstArgument(EHIPCPayload *message, NSString *channel);
EHIPCPayload *wkEvent(NSString *channel, NSArray *args);
EHIPCPayload *wkAnswer(id value);
EHIPCPayload *wkInvokeReply(NSNumber *requestId, id value, NSString *error);   // error nil: it went well
// The same with clone.js's text as it is, so that nothing here reads it
EHIPCPayload *wkAnswerText(NSString *text);
EHIPCPayload *wkInvokeReplyText(NSNumber *requestId, NSString *text);
NSString *wkResultOf(EHIPCPayload *result);     // EHForms's resultOf
// The main of a program with cases for this engine alone: PORT DIR [CASE...]. before: runs before each case, when gEngine is there.
int wkMain(int argc, char **argv, const EHCase *cases, size_t count, const EHForms *forms, unsigned seconds, void (^before)(void));
