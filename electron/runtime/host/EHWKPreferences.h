// spec: electron/content/grammar.md "Every preference is classed" -- what becomes of each webPreferences value in a WKWebView: it is as
//       the app asked, or the view is refused, or the loss is logged. electron/tests/content/test_content.py holds the rows in
//       EHWKPreferences.m to the content's tables. Foundation only
#import <Foundation/Foundation.h>

// The SDK that this program says it was linked with, as 0x000A0900 for 10.9; 0: it doesn't say
uint32_t EHWKProgramSDK(void);
// PREFERENCES: the effective ones that were accepted, not the app's own; nil: none are stated. nil: a page can have them all. Else why
// not, with the preference's name and value.
// platform: Aqua WebKit 9625.2.8.11.9.3 -- in a program linked with an SDK older than 10.11's an https page may use ws: and http: (measured
// for a WebSocket, a script and a frame: 10.9 let them through, 10.11 didn't). So allowRunningInsecureContent false is refused there. An image
// comes through with either
// stated: whether one of the security preferences, which every class of the content's states, may not be left out
NSString *EHWKRefusal(NSDictionary *preferences, uint32_t sdk, BOOL stated);
// What was accepted and has no effect here: {name: a sentence for the log}
NSDictionary *EHWKWithoutEffect(NSDictionary *preferences);
// Of zoomFactor and additionalArguments, which the view applies: nil if it isn't set, or isn't of the kind that Electron takes
NSNumber *EHWKZoomOf(NSDictionary *preferences);
NSArray *EHWKArgumentsOf(NSDictionary *preferences);
