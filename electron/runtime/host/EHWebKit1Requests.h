// What WebKit asks and tells about each resource a page loads, for the view's delegate.
#import <Foundation/Foundation.h>

@class EHWebKit1View;

// platform: Aqua WebKit 9625.2.8.11.9.3 -- it retains a web view's resource load delegate while a load runs, which would
//           keep a view that its host has let go. So the delegate is this, and not the view.
@interface EHWebKit1Requests : NSObject
@property (assign) EHWebKit1View *owner;   // nil once the view is closed
@end
