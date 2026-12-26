#import "EHWebKit1Bridge.h"
#import "EHIPCPayload+Wire.h"
#import "EHWebKit1Engine.h"
#import "EHWebKit1View.h"
#import "WebKitLegacy.h"

@implementation EHBridge

+ (BOOL)isSelectorExcludedFromWebScript:(SEL)selector {
    return !(selector == @selector(sendSync:) ||
             selector == @selector(send:) ||
             selector == @selector(log:) ||
             selector == @selector(preloadFailed:) ||
             selector == @selector(timeOfNotedPath:));
}

+ (NSString *)webScriptNameForSelector:(SEL)selector {
    if (selector == @selector(sendSync:)) return @"sendSync";
    if (selector == @selector(send:)) return @"send";
    if (selector == @selector(log:)) return @"log";
    if (selector == @selector(preloadFailed:)) return @"preloadFailed";
    if (selector == @selector(timeOfNotedPath:)) return @"timeOfNotedPath";
    return nil;
}

+ (BOOL)isKeyExcludedFromWebScript:(const char *)name { return YES; }

// Reports a preload failure the way Electron's preload-error event does.
- (void)preloadFailed:(NSString *)message {
    [_owner tell:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view) { [delegate view:view preloadFailed:message]; }];
}

// Synchronous because WebKit1 dispatches WebScriptObject calls in-process on the
// calling thread; this is what makes ipcRenderer.sendSync faithful.
- (NSString *)sendSync:(NSString *)payloadJSON {
    if (!_owner) return @"{}";
    [[self retain] autorelease];
    EHWebKit1View *view = [[_owner retain] autorelease];
    EHIPCPayload *message = [EHIPCPayload payloadWithWire:payloadJSON];
    EHFrameRef *sender = [view sender];
    // The page is blocked until this returns, so the reply must have come by then: EHChildMainProcess sees to that. The
    // view may be closed by then too; its window's answer still counts.
    __block NSString *answer = nil;
    __block BOOL answered = NO, asked = NO;
    EHAskNow(view, ^{
        id<EHEngineViewDelegate> delegate = [view heldDelegate];
        asked = ![view closed];   // what was delivered first may have closed it
        [delegate view:view answerSyncMessage:message from:sender reply:^(EHIPCPayload *reply) {
            if (answered) return;
            answered = YES;
            answer = [[reply wire] retain];
        }];
    });
    answered = YES;
    return [answer autorelease] ?: asked ? @"null" : @"{}";
}

- (void)send:(NSString *)payloadJSON {
    EHIPCPayload *message = [EHIPCPayload payloadWithWire:payloadJSON];
    EHFrameRef *sender = [_owner sender];
    [_owner tell:^(id<EHEngineViewDelegate> delegate, EHWebKit1View *view) {
        [delegate view:view didReceiveMessage:message from:sender];
    }];
}

- (NSNumber *)timeOfNotedPath:(NSString *)path { return [_owner timeOfNotedPath:path]; }

- (void)log:(NSString *)message { NSLog(@"[renderer] %@", message); }

@end
