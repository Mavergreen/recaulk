// spec: facts.h factsPost -- the program that stands in for a person's hand, by events posted to the window server
//   usage: poster click X Y                          one click there
//          poster drag X Y COUNT PREFIX SECONDS REST COUNT drags of a new file, PREFIX-N.txt, from a window of its own to there,
//                                                    each let go REST ms after it arrives. PREFIX.posted says how many were
//   X and Y count from the top left of the first screen. Exit 0 once all of it is posted, or no other drag would end within SECONDS.
#import <Cocoa/Cocoa.h>
#import "guest.h"

static NSString *current;
static volatile int dragging;

static void mouse(CGEventType type, CGPoint at) {
    CGEventRef event = CGEventCreateMouseEvent(NULL, type, at, kCGMouseButtonLeft);
    if (type != kCGEventMouseMoved) CGEventSetIntegerValueField(event, kCGMouseEventClickState, 1);
    CGEventSetFlags(event, (CGEventFlags)0);
    CGEventPost(kCGHIDEventTap, event);
    CFRelease(event);
}
static void rest(int ms) { usleep((useconds_t)ms * 1000); }

@interface PosterSource : NSView <NSDraggingSource>
@end
@implementation PosterSource
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)mouseDown:(NSEvent *)event {}
- (void)mouseDragged:(NSEvent *)event {
    if (dragging) return;
    dragging = 1;
    NSDraggingItem *item = [[[NSDraggingItem alloc] initWithPasteboardWriter:[NSURL fileURLWithPath:current]] autorelease];
    [item setDraggingFrame:NSMakeRect(0, 0, 32, 32) contents:[[NSWorkspace sharedWorkspace] iconForFileType:@"txt"]];
    [[self beginDraggingSessionWithItems:@[item] event:event source:self] setAnimatesToStartingPositionsOnCancelOrFail:NO];
}
- (NSDragOperation)draggingSession:(NSDraggingSession *)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    return NSDragOperationCopy;
}
- (void)draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)point operation:(NSDragOperation)operation { dragging = 0; }
@end

int main(int argc, char **argv) {
    only_in_the_guest();
    @autoreleasepool {
        BOOL click = argc == 4 && strcmp(argv[1], "click") == 0, drag = argc == 8 && strcmp(argv[1], "drag") == 0;
        if (!click && !drag) {
            fprintf(stderr, "usage: poster click X Y | drag X Y COUNT PREFIX SECONDS REST\n");
            return 2;
        }
        CGPoint to = CGPointMake(atof(argv[2]), atof(argv[3]));
        alarm(click ? 5 : (unsigned)atoi(argv[6]));
        if (click) {
            mouse(kCGEventMouseMoved, to);
            rest(50);
            mouse(kCGEventLeftMouseDown, to);
            rest(50);
            mouse(kCGEventLeftMouseUp, to);
            rest(50);
            return 0;
        }
        int count = atoi(argv[4]), pause = atoi(argv[7]);
        // a drag may wait a second to begin and two to end, if its session never does
        time_t last = time(NULL) + atoi(argv[6]) - 5;
        NSString *prefix = [[NSString stringWithUTF8String:argv[5]] retain];
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        double top = NSMaxY([[[NSScreen screens] objectAtIndex:0] frame]);
        // left of the window the drags go to, which is where its host puts it, and above whatever else is there
        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(60, 380, 160, 120) styleMask:NSBorderlessWindowMask
                                                         backing:NSBackingStoreBuffered defer:NO];
        [window setLevel:NSFloatingWindowLevel];
        [window setContentView:[[PosterSource new] autorelease]];
        [window orderFrontRegardless];
        CGPoint from = CGPointMake(140, top - 440);
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            rest(500);
            for (int n = 0; n < count && time(NULL) < last; n++) {
                @autoreleasepool {
                    NSString *file = [NSString stringWithFormat:@"%@-%d.txt", prefix, n];
                    [@"stage2 drop\n" writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:NULL];
                    current = [file retain];
                    mouse(kCGEventMouseMoved, from);
                    rest(50);
                    mouse(kCGEventLeftMouseDown, from);
                    rest(50);
                    for (int step = 1; step <= 4; step++, rest(20)) mouse(kCGEventLeftMouseDragged, CGPointMake(from.x + 3 * step, from.y));
                    for (int waited = 0; !dragging && waited < 1000; waited += 20) rest(20);
                    rest(200);
                    mouse(kCGEventLeftMouseDragged, to);
                    rest(pause);
                    mouse(kCGEventLeftMouseUp, to);
                    [[NSString stringWithFormat:@"%d\n", n + 1] writeToFile:[prefix stringByAppendingString:@".posted"] atomically:YES
                                                                  encoding:NSUTF8StringEncoding error:NULL];
                    for (int waited = 0; dragging && waited < 2000; waited += 20) rest(20);
                    dragging = 0;
                }
            }
            exit(0);
        });
        [NSApp run];
    }
    return 1;
}
