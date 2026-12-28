// The object a page finds as window.__electronHostBridge, for messages from the renderer to the app's main process.
#import <Foundation/Foundation.h>

@class EHWebKit1View;

@interface EHBridge : NSObject
@property (assign) EHWebKit1View *owner;   // nil once the view is closed
- (NSString *)sendSync:(NSString *)payloadJSON;
- (void)send:(NSString *)payloadJSON;
- (void)log:(NSString *)message;
- (void)preloadFailed:(NSString *)message;
- (NSNumber *)timeOfNotedPath:(NSString *)path;   // EHWebKit1View.h
@end
