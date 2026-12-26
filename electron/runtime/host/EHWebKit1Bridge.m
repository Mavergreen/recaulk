#import "EHWebKit1Bridge.h"
#import "EHIPCPayload+Wire.h"
#import "EHWebKit1View.h"
#import "WebKitLegacy.h"

@implementation EHBridge

+ (BOOL)isSelectorExcludedFromWebScript:(SEL)selector {
    return !(selector == @selector(sendSync:) ||
             selector == @selector(send:) ||
             selector == @selector(log:) ||
             selector == @selector(preloadFailed:));
}

+ (NSString *)webScriptNameForSelector:(SEL)selector {
    if (selector == @selector(sendSync:)) return @"sendSync";
    if (selector == @selector(send:)) return @"send";
    if (selector == @selector(log:)) return @"log";
    if (selector == @selector(preloadFailed:)) return @"preloadFailed";
    return nil;
}

+ (BOOL)isKeyExcludedFromWebScript:(const char *)name { return YES; }

// Reports a preload failure the way Electron's preload-error event does.
- (void)preloadFailed:(NSString *)message {
    [[_owner heldDelegate] view:_owner preloadFailed:message];
}

// Synchronous because WebKit1 dispatches WebScriptObject calls in-process on the
// calling thread; this is what makes ipcRenderer.sendSync faithful.
- (NSString *)sendSync:(NSString *)payloadJSON {
    if (!_owner) return @"{}";
    // The page is blocked until this returns, so the reply must have come by then: EHChildMainProcess sees to that. The
    // view may be closed by then too; its window's answer still counts.
    __block NSString *answer = nil;
    __block BOOL answered = NO;
    [[_owner heldDelegate] view:_owner answerSyncMessage:[EHIPCPayload payloadWithWire:payloadJSON]
                           from:[_owner sender] reply:^(EHIPCPayload *reply) {
        if (answered) return;
        answered = YES;
        answer = [[reply wire] retain];
    }];
    answered = YES;
    return [answer autorelease] ?: @"null";
}

- (void)send:(NSString *)payloadJSON {
    [[_owner heldDelegate] view:_owner didReceiveMessage:[EHIPCPayload payloadWithWire:payloadJSON] from:[_owner sender]];
}

- (void)log:(NSString *)message { NSLog(@"[renderer] %@", message); }

@end
