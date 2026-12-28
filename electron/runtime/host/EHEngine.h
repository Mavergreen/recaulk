// The engine that draws pages, as the host sees it: what the host asks of it, and what it reports back. EHWebKit1Engine
// is the only one so far. Main thread only, unless marked.
//
// - A completion, decision, reply or event may come before the call that asks for it returns, or on a later turn; both
//   must work. A block named "completion", "decision" or "reply" is called exactly once: a second call does nothing.
//   Copy it to call it after returning. To be answered before returning: openRequested: and menuItemsForContext:defaults:,
//   and with WebKit1 also answerSyncMessage:, runDialog:, decideRequest: and decideDestinationForName:. What any view had to
//   tell before one of these is told first, inside the same call.
// - The host may close a view inside any event. The engine holds the view, and what it passes, across each delegate call,
//   and checks "closed" before it sends another event; the host holds its own delegate object the same way.
// - close: a call still inside its callback keeps the answer that callback gives. What is held past its callback is
//   answered by close: a completion with an error or an empty result, a decision with cancel or no, a message with nil.
//   One exception: a decision about a request. Its load is gone, so WebKit is given nil whatever the callback answers.
// - Messages come in the order one document sent them, synchronous ones included.
#import <Cocoa/Cocoa.h>

@class EHIPCPayload;
@protocol EHEngineView, EHEngineDataStore, EHEngineDownload;
@protocol EHEngineDelegate, EHEngineViewDelegate, EHEngineDownloadDelegate;

typedef NS_ENUM(NSInteger, EHWorld) { EHWorldPage = 0, EHWorldPreload = 1 };

@interface EHFrameRef : NSObject <NSCopying>        // who sent it, or where it goes
@property (readonly) NSInteger viewId;
@property (readonly) NSString *documentId;          // new for each document
@property (readonly) NSString *frameId;
@property (readonly) BOOL isMainFrame;
@property (readonly) NSString *url, *origin;         // of that document when it sent, not when it is read
@property (readonly) EHWorld world;
// NO: the engine can't tell which frame called (WebKit1). Then documentId, url and origin are the main document's, frameId
// is nil, isMainFrame says nothing, and none of them, only viewId, may authorize anything.
@property (readonly) BOOL attributed;
+ (EHFrameRef *)frameWithViewId:(NSInteger)viewId documentId:(NSString *)documentId frameId:(NSString *)frameId
    isMainFrame:(BOOL)isMainFrame url:(NSString *)url origin:(NSString *)origin world:(EHWorld)world
    attributed:(BOOL)attributed;                    // isEqual: and hash: view, document, frame, world
@end

typedef NS_ENUM(NSInteger, EHPolicy) { EHPolicyCancel = 0, EHPolicyAllow = 1, EHPolicyDownload = 2 };

// A page's wish for a new view. Valid only during openRequested:.
@interface EHOpenRequest : NSObject                  // made by the engine, which keeps the native configuration private
@property (readonly) NSString *url, *frameName;     // frameName and features: nil when the engine isn't told
@property (readonly) NSDictionary *features;        // of "x", "y", "width", "height", "menubar", "toolbar", "status" and "resizable",
                                                    // NSNumbers, those that the page gave. Not told: that it gave any other
@property (readonly) BOOL viaLink;                  // YES: a link or form with a target. NO: window.open
@property (readonly) EHFrameRef *opener;
// The address that the new page would be sent as its referrer, after the page's policy, which the engine isn't told; "" for none, nil
// when it can't tell
@property (copy) NSString *referrer;                // set by the engine
+ (EHOpenRequest *)requestWithURL:(NSString *)url frameName:(NSString *)frameName features:(NSDictionary *)features
    viaLink:(BOOL)viaLink opener:(EHFrameRef *)opener;   // for an engine
@end

@interface EHPreloadScript : NSObject               // WebKit1 has one world, and runs every script in the main frame
@property (copy) NSString *source;
@property EHWorld world;
@property BOOL allFrames;
@end

@interface EHViewConfiguration : NSObject
@property NSInteger viewId;                         // never used twice in a process
@property NSRect frame;
@property (retain) id<EHEngineDataStore> dataStore;
@property (copy) NSDictionary *webPreferences;      // the app's, unread by the host
@property (copy) NSArray *preloadScripts;           // EHPreloadScript
@property (copy) NSString *userAgent;
@property BOOL reportsDragRegions;
@property (assign) id<EHEngineViewDelegate> delegate;
@property (retain) EHOpenRequest *openRequest;      // only for a window.open child, which the engine then loads itself
@end

// In the userInfo of didFailLoadOfURL:error:'s NSURLErrorCancelled: @YES if the page that was there asked to stay, and so ended the load
extern NSString *const EHStoppedByPageKey;

@protocol EHEngine <NSObject>
@property (assign) id<EHEngineDelegate> delegate;
@property (readonly) BOOL reportsParsing;           // whether its views send viewDOMDidLoad:
// nil for a window.open child whose data store isn't its opener's
- (id<EHEngineView>)createViewWithConfiguration:(EHViewConfiguration *)configuration;
// partition: nil and @"" both mean the default session. One partition always gives the same object; nil if it can't be kept
// apart, and then the window must be refused. WebKit1 has one session, and gives that for every partition.
- (id<EHEngineDataStore>)dataStoreForPartition:(NSString *)partition;
// response: what the app's handler gave: "error", or "redirect", or "path" or base64 "data" with "statusCode", "headers" and
// "mimeType". One for a request that has gone does nothing.
- (void)completeSchemeRequest:(NSNumber *)requestId with:(NSDictionary *)response;
@end

@protocol EHEngineView <NSObject>
// With none there is nobody to ask, and every decision is cancel or no: no page is loaded by its address then.
@property (assign) id<EHEngineViewDelegate> delegate;
@property (readonly) NSInteger viewId;
// The same object for the view's whole life, which the host may move, clip, hide or size to zero. The host never
// reads its pixels; edgeColorWithCompletion: is for that. It answers zoomPageIn:, zoomPageOut: and resetPageZoom:, which
// menus send down the responder chain.
@property (readonly) NSView *view;
@property (readonly) BOOL closed;
@property (copy) NSArray *preloadScripts;           // takes effect at the next document
- (void)loadURL:(NSString *)url;                    // number 0: as the page's own loads, with no promise that it ends
// The host gives a number to one load only, but for 0. Every load with another number ends with exactly one event in which
// eventLoadNumber is that number, unless the view closes first:
// - didFinishLoadOfURL:.
// - didNavigateInPageToURL:, for a place in the page already shown (page#x), however the host wrote the address. An engine may
//   also load the page again for the place that it is at.
// - didFailLoadOfURL:error:. The error is NSURLErrorCancelled, in NSURLErrorDomain, for a load that decideNavigationToURL:
//   didn't allow or that was stopped or replaced, whether or not it had started or its page is shown; so also for a page that
//   hadn't finished, even if the load that replaces it then fails. A javascript: address ends so too. An address that isn't
//   valid, and a load that fails by itself, give another code. One that decideResponse: didn't allow gives an error whose code
//   isn't promised. A load that becomes a download ends as one that wasn't allowed: the download is told of by itself.
//   When the page's process goes, each load that hasn't ended does, with another code, and pageProcessGone: comes after that.
// Within one load the order is viewDidStartLoading:, didCommitURL:, the end; after the end nothing more is told of it. A load
// can end without its start or commit, but a page that finishes had both, and a move in the page has neither. A redirect doesn't
// change the number. The end never comes inside the loadURL:number: that began the load. The host may call this view inside any
// of these events, and each load still ends as above. When one load replaces another, the first one's end may come before or
// after the second one's start.
- (void)loadURL:(NSString *)url number:(NSInteger)number;
// Inside viewDidStartLoading:, didFinishLoadOfURL:, didFailLoadOfURL:error: and didNavigateInPageToURL:, the number of the load
// it is about; 0 for one that the page began, a reload or a step through the history, and outside those events.
@property (readonly) NSInteger eventLoadNumber;
// Not for a page of the app's: WebKit1 crashes if the view is closed while the engine asks about this load's request (seen on
// 10.9, in DocumentLoader::tryLoadingSubstituteData). After loadURL: it does not. In a view that has been given a number,
// this load's viewDidStartLoading: comes inside that very question if the host answers decideRequest:, so don't close it there.
- (void)loadHTML:(NSString *)html baseURL:(NSURL *)base;
- (void)reloadIgnoringCache:(BOOL)ignoringCache;
- (void)stop;
- (void)reloadInFreshPage;                          // reloadRenderer
- (BOOL)goBack;
- (BOOL)goForward;
- (BOOL)goToIndex:(NSInteger)index;
- (void)clearHistory;                               // it may load the current page again
@property (readonly) BOOL canGoBack, canGoForward;
// After goBack, goForward or goToIndex:, historyURL is the entry being moved to, at once and until that load commits or
// fails. An engine whose WebKit doesn't say which that is must note it.
@property (readonly) NSString *currentURL, *historyURL;
// Of the main document shown, as its messages name it (EHFrameRef): it has changed before didCommitURL: is told. nil: the engine
// can't tell (WebKit1), or there is no document yet.
@property (readonly) NSString *documentId;
@property (copy) NSString *userAgent;
@property double zoomFactor;
@property BOOL spellChecking;
- (void)evaluate:(NSString *)script inFrame:(EHFrameRef *)frame world:(EHWorld)world
      completion:(void (^)(EHIPCPayload *result, NSError *error))completion;          // nil frame: main frame
- (void)pushMessage:(EHIPCPayload *)message toFrame:(EHFrameRef *)frame;   // dropped if its document is gone; nil: the current one
// options: "backward" and "matchCase", NSNumbers. It goes round the end of the page.
- (void)find:(NSString *)text options:(NSDictionary *)options completion:(void (^)(BOOL found))completion;
- (void)stopFind;                                   // and clears the selection, which is what marks a match
// copy, cut, paste, selectAll, delete, undo, redo, selectWord or unselect; any other does nothing
- (void)performEditingCommand:(NSString *)command;
- (void)captureRect:(NSRect)rect completion:(void (^)(NSBitmapImageRep *image))completion;   // NSZeroRect: all of it
// of the whole page. options: none are read yet
- (void)PDFWithOptions:(NSDictionary *)options completion:(void (^)(NSData *pdf, NSError *error))completion;
- (void)printShowingPanel:(BOOL)showsPanel completion:(void (^)(BOOL printed))completion;
// Called by the host inside filesEntering:, and before it answers chooseFiles:. The preload's world has their paths, names
// and sizes, and their times, before the page sees the files. Without a preload it does nothing.
- (void)noteFilePaths:(NSArray *)paths;
// Answered at once, from what the engine knows now. WebKit1 asks WebKit afresh; another may know only what the page last
// reported.
- (BOOL)pointDragsWindow:(NSPoint)windowPoint;
// The colour at the right end of the page's last row; nil if it isn't opaque or isn't known.
- (void)edgeColorWithCompletion:(void (^)(NSColor *color))completion;
@property (getter=isFrozen) BOOL frozen;            // holds the page still during a live resize
- (void)askToUnloadWithCompletion:(void (^)(BOOL mayClose))completion;   // WebKit1: YES at once; uncalled in stage 1
- (void)close;                                      // idempotent; after it no event names this view
@end

@protocol EHEngineDataStore <NSObject>
// For existing views, from their next load, which may then replace the page's native view. The app must be told of a NO.
// WebKit1 takes any scheme, for every store.
- (BOOL)registerScheme:(NSString *)scheme privileges:(NSSet *)privileges;            // Electron's names; NO if it can't be honoured
- (void)unregisterScheme:(NSString *)scheme;
- (BOOL)handlesScheme:(NSString *)scheme;
// filter: "url", which an empty one leaves out, "name" and "domain", part of one; strings, all optional. A cookie: "name",
// "value", "domain" and "path", strings; "secure", "httpOnly" and "session", NSNumbers; "expirationDate", in seconds, if it
// has one.
- (void)cookiesMatching:(NSDictionary *)filter completion:(void (^)(NSArray *cookies))completion;
// details: as a cookie has them, and "url", whose host is the domain if none is given. error: Electron's words, for the promise to
// reject with; nothing has changed then
- (void)setCookie:(NSDictionary *)details completion:(void (^)(NSString *error))completion;
- (void)removeCookieNamed:(NSString *)name url:(NSString *)url completion:(void (^)(void))completion;
// change: "cookie"; "removed", an NSNumber; "cause", what happened, which index.js turns into the names that the app's release has:
// "explicit" or "overwrite", or for a cookie that is set again "unchanged", or "unchanged-value" if something else of it did. A removed
// one: "explicit" by the app's command, "overwrite" before the one that takes its place, "expired-overwrite" if that one had ended
// already, "expired" if its own time came (WKWebView tells of that at the next change). It has its value where the engine knows it,
// and may lack it (WebKit1). nil: stop.
- (void)setCookieObserver:(void (^)(NSDictionary *change))observer;
- (void)clearCacheWithCompletion:(void (^)(void))completion;
- (void)cacheSizeWithCompletion:(void (^)(unsigned long long bytes))completion;
- (void)clearCredentialsWithCompletion:(void (^)(void))completion;
// types: Electron's names; nil or empty: all. nil or empty origin: every one. WebKit1 clears "cookies", its one cache for
// "cachestorage" or "filesystem", and "localstorage"; it narrows only the cookies to the origin.
- (void)clearData:(NSArray *)types origin:(NSString *)origin completion:(void (^)(void))completion;
// The app started it. This one's and resumeDownload:path:'s may not have begun when it is returned. Cancelled before that, it
// never begins, and offers no resume data.
- (id<EHEngineDownload>)downloadRequest:(NSURLRequest *)request;
// Goes on with a file that an earlier download left at path, and adds to it. It does not ask for a destination: the app was
// asked when that one began, and must not be asked again. It may tell of no response. WebKit1 does neither (10.9's
// NSURLDownload, measured: engine.m download_resumed).
- (id<EHEngineDownload>)resumeDownload:(NSData *)resumeData path:(NSString *)path;
@end

// It sends no event before downloadRequest:, resumeDownload:path: or startedDownload:inView: has returned, so there is
// time to set its delegate.
@protocol EHEngineDownload <NSObject>
@property (assign) id<EHEngineDownloadDelegate> delegate;
@property (readonly) NSString *url;                 // @"" for one WebKit1 started by itself, as today
// nil: none offered. Until the completion is called, events may still come.
- (void)cancelWithResumeData:(void (^)(NSData *resumeData))completion;
@end

@protocol EHEngineDownloadDelegate <NSObject>
- (void)downloadDidBegin:(id<EHEngineDownload>)download;
- (void)download:(id<EHEngineDownload>)download didReceiveResponse:(NSURLResponse *)response;
- (void)download:(id<EHEngineDownload>)download didReceiveBytes:(NSUInteger)length;
- (void)download:(id<EHEngineDownload>)download decideDestinationForName:(NSString *)name
        decision:(void (^)(NSString *path, BOOL overwrite))decision;                 // nil path cancels
- (void)downloadDidFinish:(id<EHEngineDownload>)download;
- (void)download:(id<EHEngineDownload>)download didFailWithError:(NSError *)error;
@end

@protocol EHEngineDelegate <NSObject>               // EHApp
// request: "requestId", an NSNumber; "url", "method" and "scheme", strings; "headers"; "partition", the name of the store that it came
// from, "" for the default one
- (void)engine:(id<EHEngine>)engine startedSchemeRequest:(NSDictionary *)request;    // any thread
- (void)engine:(id<EHEngine>)engine startedDownload:(id<EHEngineDownload>)download
        inView:(id<EHEngineView>)view;              // nil when the engine isn't told which view
@end

@protocol EHEngineViewDelegate <NSObject>           // one EHWindow per view
- (void)view:(id<EHEngineView>)view didReceiveMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame;
- (void)view:(id<EHEngineView>)view answerSyncMessage:(EHIPCPayload *)message from:(EHFrameRef *)frame
       reply:(void (^)(EHIPCPayload *reply))reply;
- (void)view:(id<EHEngineView>)view preloadFailed:(NSString *)message;
- (void)viewDidStartLoading:(id<EHEngineView>)view;
- (void)view:(id<EHEngineView>)view didCommitURL:(NSString *)url;
- (void)view:(id<EHEngineView>)view didNavigateInPageToURL:(NSString *)url;
- (void)view:(id<EHEngineView>)view willRedirectToURL:(NSString *)url;
- (void)view:(id<EHEngineView>)view didFinishLoadOfURL:(NSString *)url;
- (void)view:(id<EHEngineView>)view didFailLoadOfURL:(NSString *)url error:(NSError *)error;
- (void)view:(id<EHEngineView>)view didChangeTitle:(NSString *)title;                // once for each change
- (void)view:(id<EHEngineView>)view didChangeFavicons:(NSArray *)urls;               // unsent in stage 1
- (void)view:(id<EHEngineView>)view pageProcessGone:(NSString *)reason;              // unsent in stage 1
- (void)view:(id<EHEngineView>)view decideNavigationToURL:(NSString *)url isMainFrame:(BOOL)isMainFrame
    decision:(void (^)(EHPolicy policy))decision;
- (void)view:(id<EHEngineView>)view decideResponse:(NSURLResponse *)response canShow:(BOOL)canShow
    decision:(void (^)(EHPolicy policy))decision;                                    // the engine does the download
- (id<EHEngineView>)view:(id<EHEngineView>)view openRequested:(EHOpenRequest *)request;   // nil: no child
- (void)view:(id<EHEngineView>)view filesEntering:(NSArray *)paths;                  // dragged over the page
- (void)view:(id<EHEngineView>)view runDialog:(NSString *)kind text:(NSString *)text
    decision:(void (^)(BOOL accepted))decision;                                      // "alert", "confirm"
// options: "multiple", an NSNumber. nil paths: none chosen.
- (void)view:(id<EHEngineView>)view chooseFiles:(NSDictionary *)options decision:(void (^)(NSArray *paths))decision;
- (void)view:(id<EHEngineView>)view decidePermission:(NSString *)permission from:(EHFrameRef *)frame
    decision:(void (^)(BOOL allow))decision;                                         // unsent in stage 1
- (void)view:(id<EHEngineView>)view console:(NSDictionary *)entry;   // "message", "lineNumber", "sourceURL", as WebKit1 has them
@optional
// The document that is shown has been parsed: once for each, after didCommitURL:, and never for one whose parsing didn't end. Without
// this method the host takes the end of the load for it.
- (void)viewDOMDidLoad:(id<EHEngineView>)view;
// The page asked to stay, at a load, a reload, its own move or askToUnloadWithCompletion:. Answered once, perhaps later. Without this
// method the page stays.
- (void)view:(id<EHEngineView>)view pagePreventsUnload:(void (^)(BOOL leaveAnyway))answer;
// The page called window.close(). WebKit1 never sends it, as today.
- (void)viewWantsToClose:(id<EHEngineView>)view;
// context: "linkURL", "srcURL" and "selectionText", strings; "isEditable", an NSNumber. An engine that can't ask never sends it.
- (NSArray *)view:(id<EHEngineView>)view menuItemsForContext:(NSDictionary *)context defaults:(NSArray *)items;
// An engine that cannot intercept requests never sends the two below; the feature is then partial (stage 3).
// stage: "beforeRequest", then "beforeSendHeaders", which describes the request that the first decision gave. nil cancels.
// If the decision closes the view, or stops or replaces the load of the page itself, it is not used, and nothing more is
// asked or told. If it stops a page that is already shown, WebKit1 still uses it for a resource of that page.
// details: "requestId", "url", "method" and "resourceType", strings; "requestHeaders"
- (void)view:(id<EHEngineView>)view decideRequest:(NSURLRequest *)request stage:(NSString *)stage
     details:(NSDictionary *)details decision:(void (^)(NSURLRequest *request))decision;
// stage: "sendHeaders", with the details above; "headersReceived", then "responseStarted", with "requestId", "url",
// "statusCode", "responseHeaders" and "resourceType"; "completed" or "errorOccurred", with "requestId", "url" and, for
// the second, "error"
- (void)view:(id<EHEngineView>)view request:(NSString *)stage details:(NSDictionary *)details;
@end
