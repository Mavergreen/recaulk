#import <AppKit/AppKit.h>
#import <CoreVideo/CoreVideo.h>
#include <assert.h>
#include <math.h>
#include <stdio.h>

static void insets(void) {
    NSEdgeInsets a = {1, 2, 3, 4}, b = a;
    assert(NSEdgeInsetsEqual(a, b));
    b.top++; assert(!NSEdgeInsetsEqual(a, b));
    b = a; b.left++; assert(!NSEdgeInsetsEqual(a, b));
    b = a; b.bottom++; assert(!NSEdgeInsetsEqual(a, b));
    b = a; b.right++; assert(!NSEdgeInsetsEqual(a, b));
    b = a; a.left = -0.; b.left = +0.; assert(NSEdgeInsetsEqual(a, b));
    a.left = b.left = NAN; assert(!NSEdgeInsetsEqual(a, b));
}

static void attachments(void) {
    CVPixelBufferRef p = NULL;
    assert(CVPixelBufferCreate(NULL, 8, 8, kCVPixelFormatType_32BGRA, NULL, &p) == kCVReturnSuccess);
    CVBufferRemoveAllAttachments(p);
    CVAttachmentMode yes = kCVAttachmentMode_ShouldPropagate, no = kCVAttachmentMode_ShouldNotPropagate;
    CFDictionaryRef empty = CVBufferCopyAttachments(p, yes);
    assert(empty && !CFDictionaryGetCount(empty));
    CVBufferSetAttachment(p, CFSTR("a"), CFSTR("first"), yes);
    CVBufferSetAttachment(p, CFSTR("b"), CFSTR("second"), no);
    CFDictionaryRef first = CVBufferCopyAttachments(p, yes);
    CFDictionaryRef second = CVBufferCopyAttachments(p, no);
    CVBufferSetAttachment(p, CFSTR("a"), CFSTR("changed"), yes);
    CVBufferRemoveAllAttachments(p);
    CVPixelBufferRelease(p);
    assert(!CFDictionaryGetCount(empty));
    assert(first && CFDictionaryGetCount(first) == 1 && CFDictionaryContainsKey(first, CFSTR("a")));
    assert(second && CFDictionaryGetCount(second) == 1 && CFDictionaryContainsKey(second, CFSTR("b")));
    assert(CFEqual(CFDictionaryGetValue(first, CFSTR("a")), CFSTR("first")));
    assert(CFEqual(CFDictionaryGetValue(second, CFSTR("b")), CFSTR("second")));
    CFRelease(empty);
    CFRelease(first);
    CFRelease(second);
}

int main(void) {
    insets();
    attachments();
    puts("framework values OK");
    return 0;
}
