#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>
#import <QuartzCore/QuartzCore.h>
#import <VideoToolbox/VideoToolbox.h>
#import <recaulk/framework-strings.h>
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 101400
#import <UserNotifications/UserNotifications.h>
#endif
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 120000
#import <AuthenticationServices/AuthenticationServices.h>
#endif
#include <assert.h>
#include <math.h>
#include <limits.h>
#include <string.h>
#include <stdio.h>

/* xcrun clang metrics.m -framework Cocoa -framework CoreServices -o metrics && ./metrics on macOS 15.8.3
 * printed these eight-byte values with %a (Mavergreen/recaulk Actions run 50081003850). */
static void appkit_metrics(void) {
    const CGFloat *metrics[] = {
        &NSFontWeightUltraLight, &NSFontWeightLight, &NSFontWeightRegular,
        &NSFontWeightMedium, &NSFontWeightSemibold, &NSFontWeightBold,
        &NSViewNoIntrinsicMetric, &NSSplitViewItemUnspecifiedDimension
    };
    const CGFloat expected[] = {
        -0x1.99999ap-1, -0x1.99999ap-2, 0x0p+0,
        0x1.d70a3ep-3, 0x1.333334p-2, 0x1.99999ap-2,
        -0x1p+0, -0x1p+0
    };
    assert(sizeof metrics / sizeof *metrics == sizeof expected / sizeof *expected);
    for (size_t i = 0; i < sizeof metrics / sizeof *metrics; ++i)
        assert(*metrics[i] == expected[i]);
}

/* xcrun clang values.m -framework Cocoa -framework AVFoundation -o values && ./values
 * printed the NSString at each dlsym address on Intel macOS 15.8.3, SDK 15.5.
 * Reference client and output in Mavergreen/recaulk Actions run 50207399507. */
static void framework_strings(void) {
    const struct { NSString *const *slot; CFStringRef expected; } cases[] = {
        { &NSCollectionElementKindSectionFooter, CFSTR("UICollectionElementKindSectionFooter") },
        { &NSCollectionElementKindSectionHeader, CFSTR("UICollectionElementKindSectionHeader") },
        { &NSImageNameTouchBarCommunicationAudioTemplate, CFSTR("NSTouchBarCommunicationAudioTemplate") },
        { &NSImageNameTouchBarCommunicationVideoTemplate, CFSTR("NSTouchBarCommunicationVideoTemplate") },
        { &NSImageNameTouchBarPauseTemplate, CFSTR("NSTouchBarPauseTemplate") },
        { &NSImageNameTouchBarPlayTemplate, CFSTR("NSTouchBarPlayTemplate") },
        { &NSImageNameTouchBarRecordStopTemplate, CFSTR("NSTouchBarRecordStopTemplate") },
        { &NSImageNameTouchBarSearchTemplate, CFSTR("NSTouchBarSearchTemplate") },
        { &NSTextListMarkerDecimal, CFSTR("{decimal}") },
        { &NSTextListMarkerDisc, CFSTR("{disc}") },
        { &NSTouchBarItemIdentifierFlexibleSpace, CFSTR("NSTouchBarItemIdentifierFlexibleSpace") },
        { &NSTouchBarItemIdentifierOtherItemsProxy, CFSTR("NSTouchBarItemIdentifierOtherItemsProxy") },
        { &AVAudioApplicationInputMuteStateChangeNotification, CFSTR("AVAudioApplicationInputMuteStateChangeNotification") },
        { &AVCaptureDeviceTypeBuiltInWideAngleCamera, CFSTR("AVCaptureDeviceTypeBuiltInWideAngleCamera") },
        { &AVCaptureDeviceTypeContinuityCamera, CFSTR("AVCaptureDeviceTypeContinuityCamera") },
        { &AVCaptureDeviceTypeDeskViewCamera, CFSTR("AVCaptureDeviceTypeDeskViewCamera") },
        { &AVCaptureDeviceTypeExternal, CFSTR("AVCaptureDeviceTypeExternal") },
        { &AVCaptureDeviceTypeExternalUnknown, CFSTR("AVCaptureDeviceTypeExternal") },
        { &AVCaptureSessionInterruptionEndedNotification, CFSTR("AVCaptureSessionInterruptionEndedNotification") },
        { &AVCaptureSessionWasInterruptedNotification, CFSTR("AVCaptureSessionWasInterruptedNotification") },
        { &AVVideoAllowFrameReorderingKey, CFSTR("AllowFrameReordering") },
        { &AVVideoCodecTypeH264, CFSTR("avc1") },
        { &AVVideoCodecTypeHEVC, CFSTR("hvc1") },
        { &AVVideoExpectedSourceFrameRateKey, CFSTR("ExpectedFrameRate") },
        { &AVVideoH264EntropyModeCABAC, CFSTR("CABAC") },
        { &AVVideoH264EntropyModeKey, CFSTR("H264EntropyMode") },
    };
    for (size_t i = 0; i < sizeof cases / sizeof *cases; ++i) {
        CFStringRef value = (CFStringRef)*cases[i].slot;
        assert(value && CFGetTypeID(value) == CFStringGetTypeID());
        assert(CFEqual(value, cases[i].expected));
    }
}

/* xcrun clang names.m -framework Cocoa -o names && ./names on Intel macOS
 * 15.8.3 printed these values (Mavergreen/recaulk Actions run 50256365601).
 * Exercise the binary import too. The 10.9 Foundation header marks its
 * NSFileProtectionComplete declaration unavailable to macOS source. */
extern const CFStringRef protectionComplete __asm__("_NSFileProtectionComplete");
static void additional_strings(void) {
    const struct { CFStringRef actual, expected; } cases[] = {
        { (CFStringRef)protectionComplete, CFSTR("NSFileProtectionComplete") },
        { (CFStringRef)NSPresentationIntentAttributeName, CFSTR("NSPresentationIntent") },
        { (CFStringRef)kCACornerCurveCircular, CFSTR("circular") },
        { (CFStringRef)kCACornerCurveContinuous, CFSTR("continuous") },
        { (CFStringRef)kCAFilterDivideBlendMode, CFSTR("divideBlendMode") },
        { (CFStringRef)kVTCompressionPropertyKey_BaseLayerFrameRateFraction, CFSTR("BaseLayerFrameRateFraction") },
        { (CFStringRef)kVTCompressionPropertyKey_MaxAllowedFrameQP, CFSTR("MaxAllowedFrameQP") },
        { (CFStringRef)kVTEncodeFrameOptionKey_BaseFrameQP, CFSTR("BaseFrameQP") },
        { (CFStringRef)kVTVideoEncoderSpecification_EnableLowLatencyRateControl, CFSTR("EnableLowLatencyRateControl") },
        { (CFStringRef)UNNotificationDefaultActionIdentifier, CFSTR("com.apple.UNNotificationDefaultActionIdentifier") },
        { (CFStringRef)UNNotificationDismissActionIdentifier, CFSTR("com.apple.UNNotificationDismissActionIdentifier") },
        { (CFStringRef)ASAuthorizationPublicKeyCredentialAttestationKindDirect, CFSTR("direct") },
        { (CFStringRef)ASAuthorizationPublicKeyCredentialResidentKeyPreferenceRequired, CFSTR("required") },
        { (CFStringRef)ASAuthorizationPublicKeyCredentialUserVerificationPreferenceRequired, CFSTR("required") },
    };
    for (size_t i = 0; i < sizeof cases / sizeof *cases; ++i) {
        assert(cases[i].actual && CFGetTypeID(cases[i].actual) == CFStringGetTypeID());
        assert(CFEqual(cases[i].actual, cases[i].expected));
    }
}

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

/* spec: PROVENANCE.md "CoreVideo color metadata" -- observed on macOS 15.8.3. */
static void color_values(void) {
    assert(CFEqual(kCVImageBufferColorPrimaries_ITU_R_2020, CFSTR("ITU_R_2020")));
    assert(CFEqual(kCVImageBufferTransferFunction_ITU_R_2020, CFSTR("ITU_R_2020")));
    assert(CFEqual(kCVImageBufferTransferFunction_ITU_R_2100_HLG, CFSTR("ITU_R_2100_HLG")));
    assert(CFEqual(kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, CFSTR("SMPTE_ST_2084_PQ")));
    assert(CFEqual(kCVImageBufferTransferFunction_SMPTE_ST_428_1, CFSTR("SMPTE_ST_428_1")));
    assert(CFEqual(kCVImageBufferYCbCrMatrix_ITU_R_2020, CFSTR("ITU_R_2020")));
    assert(CFEqual(kCVPixelBufferMetalCompatibilityKey, CFSTR("MetalCompatibility")));

    const struct { int code; const char *primaries, *transfer, *matrix; } known[] = {
        {1, "ITU_R_709_2", "ITU_R_709_2", "ITU_R_709_2"},
        {5, "EBU_3213", NULL, NULL},
        {6, "SMPTE_C", "ITU_R_709_2", "ITU_R_601_4"},
        {7, NULL, "SMPTE_240M_1995", "SMPTE_240M_1995"},
        {8, NULL, "Linear", NULL},
        {9, "ITU_R_2020", NULL, "ITU_R_2020"},
        {11, "DCI_P3", NULL, NULL},
        {12, "P3_D65", NULL, NULL},
        {13, NULL, "IEC_sRGB", NULL},
        {14, NULL, "ITU_R_709_2", "ITU_R_2100_ICtCp"},
        {15, NULL, "ITU_R_709_2", "IPT_C2"},
        {16, NULL, "SMPTE_ST_2084_PQ", NULL},
        {17, NULL, "SMPTE_ST_428_1", NULL},
        {18, NULL, "ITU_R_2100_HLG", NULL},
        {22, "P22", NULL, NULL},
        {248, NULL, NULL, "IPT"}
    };
    const char *prefix[] = {"ColorPrimaries", "TransferFunction", "YCbCrMatrix"};
    for (int i = -3; i <= 256; ++i) {
        int code = i == -3 ? INT_MIN : i == -2 ? INT_MAX : i;
        const char *expected[3] = {NULL, NULL, NULL};
        for (size_t k = 0; k < sizeof known / sizeof *known; ++k) {
            if (known[k].code != code) continue;
            expected[0] = known[k].primaries;
            expected[1] = known[k].transfer;
            expected[2] = known[k].matrix;
        }
        CFStringRef values[] = {CVColorPrimariesGetStringForIntegerCodePoint(code),
                                CVTransferFunctionGetStringForIntegerCodePoint(code),
                                CVYCbCrMatrixGetStringForIntegerCodePoint(code)};
        for (int j = 0; j < 3; ++j) {
            if (code == 0 || code == 2) { assert(!values[j]); continue; }
            char fallback[64], actual[64];
            snprintf(fallback, sizeof fallback, "%s#%d", prefix[j], code);
            assert(values[j] && CFStringGetCString(values[j], actual, sizeof actual, kCFStringEncodingUTF8));
            assert(strcmp(actual, expected[j] ? expected[j] : fallback) == 0);
        }
    }
}

int main(void) {
    framework_strings();
    additional_strings();
    appkit_metrics();
    insets();
    attachments();
    @autoreleasepool { color_values(); }
    puts("framework values OK");
    return 0;
}
