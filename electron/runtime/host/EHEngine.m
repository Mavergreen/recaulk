#import "EHEngine.h"

static BOOL same(NSString *a, NSString *b) { return a == b || [a isEqualToString:b]; }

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
