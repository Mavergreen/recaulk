// Who may speak for a page in WKWebView, and in which document: the secrets of the worlds' scripts, the documents and their
// tokens, and what is held for the document that is shown. Main thread only.
// spec: electron/runtime/js/world-common.js, world-preload.js, world-private.js -- the forms of all the texts
#import "EHEngine.h"
#import "EHWKImports.h"

// The address as the page has it. absoluteString writes ?q=a%7Cb for ?q=a|b, and %5B for [, though the NSURL still has the bytes as they were
NSString *EHWKTextOfURL(NSURL *url);
BOOL EHWKMayMove(NSString *from, NSString *to);   // whether a document at one address may go to the other and stay the same document
NSString *EHWKOriginOfFrame(WKFrameInfo *frame);   // "null": it has none that can be written
NSString *EHWKSiteOf(NSString *address);       // without what comes after the host, which NSURL may not parse; all of data:... or about:...

// What an engine's views share: the scripts' texts, and what an app's preloads are told of the app.
@interface EHWKSetup : NSObject
// directory: electron/runtime/js, or a copy of its clone.js, world-*.js and sandbox-surface.json
- (id)initWithDirectory:(NSString *)directory error:(NSError **)error;
@property (copy) NSDictionary *versions;       // process.versions: "electron", which chooses the sandbox's surface, "node", "chrome"
@property (copy) NSArray *argv;                // process.argv
@property (copy) NSDictionary *environment;    // process.env
@property (copy) NSString *systemVersion;      // what the main process's process.getSystemVersion() gives
// What the runtime should note of the app, on the main thread. kind and fields are the observation schema's: "entry-used", with
// "entry", once for each entry, which is an inventory id only in form, since the app's world named it; "sync-unanswered";
// "late-message-refused".
@property (copy) void (^observe)(NSString *kind, NSDictionary *fields);
@property (readonly) NSDictionary *surface;    // sandbox-surface.json's row; nil: no preload can run
@property (readonly) NSString *cloneText;      // clone.js
- (NSString *)textForWorld:(NSString *)world argument:(NSDictionary *)argument;   // "page", "preload" or "private"
- (void)noteEntry:(NSString *)entry;
@end

@interface EHWKBridge : NSObject               // one for each WKWebView
- (id)initWithSetup:(EHWKSetup *)setup viewId:(NSInteger)viewId;
@property (readonly) WKContentWorld *preloadWorld, *privateWorld;
@property BOOL webviewTag;
@property (copy) NSArray *moreArguments;       // what follows the setup's argv in process.argv: strings
@property (retain) NSArray *fileBlobs;         // the blob: addresses, without a fragment, that a document with the origin file:// may have
- (NSArray *)userScriptsForPreloads:(NSArray *)preloads;         // WKUserScript, for EHPreloadScripts
- (void)didCommitURL:(NSString *)url;          // ends the current document and opens the next. "": its address isn't known
- (void)didMoveToURL:(NSString *)url;          // the same document, at another address
@property (readonly) NSString *url;            // the current document's: its own word, once it has claimed
@property (readonly) NSString *documentId;     // nil: none is shown
@property (readonly) NSNumber *timeOrigin;     // the current document's performance.timeOrigin; nil: no world has claimed it
@property (readonly) BOOL hasPreload;          // whether the current document's preload world has claimed it
@property (readonly) BOOL hears;               // whether its private world has: it tells what the page does
- (NSString *)answerPrompt:(NSString *)text frame:(WKFrameInfo *)frame;   // a claim; nil: not ours, or refused
// Who sent this message, and its kind; nil: refuse it. world nil: it came by prompt, and the token says which. text is a
// posted message, or what EHWKPromptText gives of a prompt.
- (EHFrameRef *)frameForText:(NSString *)text frame:(WKFrameInfo *)frame world:(WKContentWorld *)world kind:(NSString **)kind;
// A frame that asks for something of WebKit itself. Only the main frame's document has an identity here
- (EHFrameRef *)refOfFrame:(WKFrameInfo *)frame;
@property (readonly) NSDictionary *message;    // what frameForText: read last: "c", "id" and "a", strings but for the number id
// A block that gives answer to completion the first time it is called. The end of the current document calls it with nil.
- (void (^)(id answer))hold:(void (^)(id answer))completion;
- (void)expire;                                // the view closes, or its process has died: nothing more is anyone's
@end

NSString *EHWKPromptText(NSString *prompt);    // nil: the page's own prompt()
NSString *EHWKPromptAnswer(NSDictionary *answer);
// clone.js's text of a JSON value, or of undefined for nil; and back. An error reads as "Name: message", undefined as nil, and
// what has no such form (a Map, a Date) as NSNull.
NSString *EHWKCloneText(id value);
id EHWKCloneValue(NSString *text);
