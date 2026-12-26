// The engine that draws pages with WebKit1's WebView, in this process.
#import "EHEngine.h"

@interface EHWebKit1Engine : NSObject <EHEngine>
+ (id<EHEngine>)engine;
@end
