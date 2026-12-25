// What the host asks of the engine that draws pages, and what the engine reports back. So far only the name of a frame.
#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, EHWorld) { EHWorldPage = 0, EHWorldPreload = 1 };

@interface EHFrameRef : NSObject <NSCopying>        // who sent it, or where it goes
@property (readonly) NSInteger viewId;
@property (readonly) NSString *documentId;          // new for each document
@property (readonly) NSString *frameId;
@property (readonly) BOOL isMainFrame;
@property (readonly) NSString *url, *origin;         // of that document when it sent, not when it is read
@property (readonly) EHWorld world;
// NO: the engine can't tell which frame called (WebKit1). Then the rest, but for viewId, must not authorize anything.
@property (readonly) BOOL attributed;
+ (EHFrameRef *)frameWithViewId:(NSInteger)viewId documentId:(NSString *)documentId frameId:(NSString *)frameId
    isMainFrame:(BOOL)isMainFrame url:(NSString *)url origin:(NSString *)origin world:(EHWorld)world
    attributed:(BOOL)attributed;                    // isEqual: and hash: view, document, frame, world
@end
