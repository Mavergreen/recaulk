// The app's own schemes, one of these for each store. WebKit takes a scheme only when a WKWebView is made, so EHWKView makes another
// when the store has got a new one.
#import "EHWKImports.h"

@class EHWKStore;

@interface EHWKSchemes : NSObject <WKURLSchemeHandler>
@property (assign) EHWKStore *store;       // whose engine's delegate is asked
@property (readonly) NSSet *names;         // in lower case
- (BOOL)add:(NSString *)scheme;            // NO for one that WebKit wouldn't take, or that is here already
- (void)remove:(NSString *)scheme;         // a page that knows it already is refused by this
- (BOOL)has:(NSString *)scheme;
- (NSSet *)addTo:(WKWebViewConfiguration *)configuration;      // gives those that it has now
- (void)complete:(NSNumber *)requestId with:(NSDictionary *)response;
@end
