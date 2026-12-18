#import <Cocoa/Cocoa.h>
#import <AVFoundation/AVFoundation.h>
#include <dlfcn.h>
#include <stdio.h>
int main(void) { @autoreleasepool {
if (![NSImage class] || ![AVAsset class]) return 1;
    for (NSString *name in @[
        @"NSCollectionElementKindSectionFooter",
        @"NSCollectionElementKindSectionHeader",
        @"NSImageNameTouchBarCommunicationAudioTemplate",
        @"NSImageNameTouchBarCommunicationVideoTemplate",
        @"NSImageNameTouchBarPauseTemplate",
        @"NSImageNameTouchBarPlayTemplate",
        @"NSImageNameTouchBarRecordStopTemplate",
        @"NSImageNameTouchBarSearchTemplate",
        @"NSTextListMarkerDecimal",
        @"NSTextListMarkerDisc",
        @"NSTouchBarItemIdentifierFlexibleSpace",
        @"NSTouchBarItemIdentifierOtherItemsProxy",
        @"AVAudioApplicationInputMuteStateChangeNotification",
        @"AVCaptureDeviceTypeBuiltInWideAngleCamera",
        @"AVCaptureDeviceTypeContinuityCamera",
        @"AVCaptureDeviceTypeDeskViewCamera",
        @"AVCaptureDeviceTypeExternal",
        @"AVCaptureDeviceTypeExternalUnknown",
        @"AVCaptureSessionInterruptionEndedNotification",
        @"AVCaptureSessionWasInterruptedNotification",
        @"AVVideoAllowFrameReorderingKey",
        @"AVVideoCodecTypeH264",
        @"AVVideoCodecTypeHEVC",
        @"AVVideoExpectedSourceFrameRateKey",
        @"AVVideoH264EntropyModeCABAC",
        @"AVVideoH264EntropyModeKey",
    ]) {
        NSString *const *p = dlsym(RTLD_DEFAULT, name.UTF8String);
        printf("%s=%s\n", name.UTF8String, p && [*p isKindOfClass:[NSString class]] ? [*p UTF8String] : "<missing>");
    }
}}
