#ifndef RECAULK_AVFOUNDATION_AVFOUNDATION_H
#define RECAULK_AVFOUNDATION_AVFOUNDATION_H

#include_next <AVFoundation/AVFoundation.h>

/* spec: README.md "Framework strings" */
#if !defined(__MAC_OS_X_VERSION_MAX_ALLOWED) || __MAC_OS_X_VERSION_MAX_ALLOWED < 101000
AVF_EXPORT NSString *const AVVideoAllowFrameReorderingKey;
AVF_EXPORT NSString *const AVVideoExpectedSourceFrameRateKey;
AVF_EXPORT NSString *const AVVideoH264EntropyModeCABAC;
AVF_EXPORT NSString *const AVVideoH264EntropyModeKey;
#endif
#if !defined(__MAC_OS_X_VERSION_MAX_ALLOWED) || __MAC_OS_X_VERSION_MAX_ALLOWED < 101300
AVF_EXPORT NSString *const AVVideoCodecTypeH264;
AVF_EXPORT NSString *const AVVideoCodecTypeHEVC;
#endif
#if !defined(__MAC_OS_X_VERSION_MAX_ALLOWED) || __MAC_OS_X_VERSION_MAX_ALLOWED < 101400
AVF_EXPORT NSString *const AVCaptureSessionInterruptionEndedNotification;
AVF_EXPORT NSString *const AVCaptureSessionWasInterruptedNotification;
#endif
#if !defined(__MAC_OS_X_VERSION_MAX_ALLOWED) || __MAC_OS_X_VERSION_MAX_ALLOWED < 101500
AVF_EXPORT NSString *const AVCaptureDeviceTypeBuiltInWideAngleCamera;
AVF_EXPORT NSString *const AVCaptureDeviceTypeExternalUnknown;
#endif
#if !defined(__MAC_OS_X_VERSION_MAX_ALLOWED) || __MAC_OS_X_VERSION_MAX_ALLOWED < 130000
AVF_EXPORT NSString *const AVCaptureDeviceTypeDeskViewCamera;
#endif
#if !defined(__MAC_OS_X_VERSION_MAX_ALLOWED) || __MAC_OS_X_VERSION_MAX_ALLOWED < 140000
AVF_EXPORT NSString *const AVAudioApplicationInputMuteStateChangeNotification;
AVF_EXPORT NSString *const AVCaptureDeviceTypeContinuityCamera;
AVF_EXPORT NSString *const AVCaptureDeviceTypeExternal;
#endif

#endif
