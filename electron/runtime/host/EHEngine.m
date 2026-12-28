#import "EHEngine.h"

static BOOL same(NSString *a, NSString *b) { return a == b || [a isEqualToString:b]; }

NSString *const EHStoppedByPageKey = @"EHStoppedByPage";

@implementation EHFrameRef

+ (EHFrameRef *)frameWithViewId:(NSInteger)viewId documentId:(NSString *)documentId frameId:(NSString *)frameId
    isMainFrame:(BOOL)isMainFrame url:(NSString *)url origin:(NSString *)origin world:(EHWorld)world
    attributed:(BOOL)attributed {
    EHFrameRef *frame = [[[self alloc] init] autorelease];
    frame->_viewId = viewId;
    frame->_documentId = [documentId copy];
    frame->_frameId = [frameId copy];
    frame->_isMainFrame = isMainFrame;
    frame->_url = [url copy];
    frame->_origin = [origin copy];
    frame->_world = world;
    frame->_attributed = attributed;
    return frame;
}

- (void)dealloc {
    [_documentId release]; [_frameId release]; [_url release]; [_origin release];
    [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone { return [self retain]; }   // it never changes

- (BOOL)isEqual:(id)object {
    if (object == self) return YES;
    if (![object isKindOfClass:[EHFrameRef class]]) return NO;
    EHFrameRef *other = object;
    return _viewId == other->_viewId && _world == other->_world
        && same(_documentId, other->_documentId) && same(_frameId, other->_frameId);
}

- (NSUInteger)hash {
    return (NSUInteger)_viewId * 31 + (NSUInteger)_world + [_documentId hash] + [_frameId hash] * 3;
}

@end

@implementation EHOpenRequest

+ (EHOpenRequest *)requestWithURL:(NSString *)url frameName:(NSString *)frameName features:(NSDictionary *)features
    viaLink:(BOOL)viaLink opener:(EHFrameRef *)opener {
    EHOpenRequest *request = [[[self alloc] init] autorelease];
    request->_url = [url copy];
    request->_frameName = [frameName copy];
    request->_features = [features copy];
    request->_viaLink = viaLink;
    request->_opener = [opener retain];
    return request;
}

- (void)dealloc {
    [_url release]; [_frameName release]; [_features release]; [_opener release]; [_referrer release];
    [super dealloc];
}

@end

@implementation EHPreloadScript
- (void)dealloc { [_source release]; [super dealloc]; }
@end

@implementation EHViewConfiguration

- (void)dealloc {
    [_dataStore release]; [_webPreferences release]; [_preloadScripts release]; [_userAgent release];
    [_openRequest release];
    [super dealloc];
}

@end
