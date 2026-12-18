#ifndef RECAULK_FRAMEWORK_STRINGS_H
#define RECAULK_FRAMEWORK_STRINGS_H

/* spec: README.md "Framework strings" -- opt in without introducing
 * framework headers that would make feature detection succeed on 10.9. */
#include <CoreFoundation/CoreFoundation.h>
#ifdef __OBJC__
#import <Foundation/Foundation.h>

#if __MAC_OS_X_VERSION_MAX_ALLOWED < 120000
FOUNDATION_EXPORT NSString *const NSPresentationIntentAttributeName;
#endif
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 101500
FOUNDATION_EXPORT NSString *const kCACornerCurveCircular;
FOUNDATION_EXPORT NSString *const kCACornerCurveContinuous;
#endif
FOUNDATION_EXPORT NSString *const kCAFilterDivideBlendMode;

#if __MAC_OS_X_VERSION_MAX_ALLOWED < 101400
FOUNDATION_EXPORT NSString *const UNNotificationDefaultActionIdentifier;
FOUNDATION_EXPORT NSString *const UNNotificationDismissActionIdentifier;
#endif
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 120000
FOUNDATION_EXPORT NSString *const ASAuthorizationPublicKeyCredentialAttestationKindDirect;
FOUNDATION_EXPORT NSString *const ASAuthorizationPublicKeyCredentialResidentKeyPreferenceRequired;
FOUNDATION_EXPORT NSString *const ASAuthorizationPublicKeyCredentialUserVerificationPreferenceRequired;
#endif
#endif

#if __MAC_OS_X_VERSION_MAX_ALLOWED < 110300
CF_EXPORT const CFStringRef kVTCompressionPropertyKey_BaseLayerFrameRateFraction;
CF_EXPORT const CFStringRef kVTVideoEncoderSpecification_EnableLowLatencyRateControl;
#endif
#if __MAC_OS_X_VERSION_MAX_ALLOWED < 120000
CF_EXPORT const CFStringRef kVTCompressionPropertyKey_MaxAllowedFrameQP;
CF_EXPORT const CFStringRef kVTEncodeFrameOptionKey_BaseFrameQP;
#endif
#endif
