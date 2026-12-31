#import "EHWKPanels.h"
#import "EHWKView.h"

@implementation EHWKOpenRequest
@synthesize configuration = _configuration, store = _store, made = _made;
- (void)dealloc { [_configuration release]; [_store release]; [_made release]; [super dealloc]; }
@end

NSDictionary *EHWKFeatures(WKWindowFeatures *features) {
    NSMutableDictionary *given = [NSMutableDictionary dictionary];
    if ([features x]) given[@"x"] = [features x];
    if ([features y]) given[@"y"] = [features y];
    if ([features width]) given[@"width"] = [features width];
    if ([features height]) given[@"height"] = [features height];
    if ([features menuBarVisibility]) given[@"menubar"] = [features menuBarVisibility];
    if ([features statusBarVisibility]) given[@"status"] = [features statusBarVisibility];
    if ([features toolbarsVisibility]) given[@"toolbar"] = [features toolbarsVisibility];
    if ([features allowsResizing]) given[@"resizable"] = [features allowsResizing];
    return given;
}

void EHWKFind(WKWebView *page, NSString *text, NSDictionary *options, void (^completion)(BOOL found)) {
    WKFindConfiguration *how = [[[WKFindConfiguration alloc] init] autorelease];
    id backward = options[@"backward"], matchCase = options[@"matchCase"];
    [how setBackwards:[backward isKindOfClass:[NSNumber class]] ? [(NSNumber *)backward boolValue] : NO];
    [how setCaseSensitive:[matchCase isKindOfClass:[NSNumber class]] ? [(NSNumber *)matchCase boolValue] : NO];
    [how setWraps:YES];
    [page findString:text ?: @"" withConfiguration:how completionHandler:^(WKFindResult *result) { completion([result matchFound]); }];
}

void EHWKCapture(WKWebView *page, NSRect rect, BOOL afterUpdates, void (^completion)(NSBitmapImageRep *pixels)) {
    WKSnapshotConfiguration *what = [[[WKSnapshotConfiguration alloc] init] autorelease];
    [what setRect:rect];
    [what setAfterScreenUpdates:afterUpdates];
    [page takeSnapshotWithConfiguration:what completionHandler:^(NSImage *image, NSError *error) {
        CGImageRef drawn = [image CGImageForProposedRect:NULL context:nil hints:nil];   // a TIFF would lose its colour space
        NSBitmapImageRep *pixels = drawn ? [[[NSBitmapImageRep alloc] initWithCGImage:drawn] autorelease] : nil;
        [pixels setSize:[image size]];
        completion(pixels);
    }];
}

// AppKit calls it once the operation has run
@interface EHWKPrintEnd : NSObject { @public void (^completion)(BOOL printed); }
@end
@implementation EHWKPrintEnd
- (void)dealloc { [completion release]; [super dealloc]; }
- (void)printOperation:(NSPrintOperation *)operation ran:(BOOL)printed context:(void *)context {
    completion(printed);
    [self release];
}
@end

// UNVERIFIED on paper. By reading (WKPrintingView.mm), WebKit draws the pages while the main thread goes on, and takes a print on that thread
// for a preview, whose first pages may be empty. Only a window's own print runs on another one.
void EHWKPrint(WKWebView *page, NSWindow *window, BOOL showsPanel, void (^completion)(BOOL printed)) {
    NSPrintOperation *operation = [page printOperationWithPrintInfo:[NSPrintInfo sharedPrintInfo]];
    [operation setShowsPrintPanel:showsPanel];
    if (!window) { completion([operation runOperation]); return; }
    EHWKPrintEnd *end = [[EHWKPrintEnd alloc] init];
    end->completion = [completion copy];
    [operation runOperationModalForWindow:window delegate:end didRunSelector:@selector(printOperation:ran:context:) contextInfo:NULL];
}
