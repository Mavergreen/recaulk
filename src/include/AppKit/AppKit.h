#ifndef RECAULK_APPKIT_APPKIT_H
#define RECAULK_APPKIT_APPKIT_H

#include_next <AppKit/AppKit.h>

/* spec: README.md "Framework strings" */
#if !defined(__MAC_OS_X_VERSION_MAX_ALLOWED) || __MAC_OS_X_VERSION_MAX_ALLOWED < 101100
APPKIT_EXTERN NSString *const NSCollectionElementKindSectionFooter;
APPKIT_EXTERN NSString *const NSCollectionElementKindSectionHeader;
#endif
#if !defined(__MAC_OS_X_VERSION_MAX_ALLOWED) || __MAC_OS_X_VERSION_MAX_ALLOWED < 101202
APPKIT_EXTERN NSString *const NSImageNameTouchBarCommunicationAudioTemplate;
APPKIT_EXTERN NSString *const NSImageNameTouchBarCommunicationVideoTemplate;
APPKIT_EXTERN NSString *const NSImageNameTouchBarPauseTemplate;
APPKIT_EXTERN NSString *const NSImageNameTouchBarPlayTemplate;
APPKIT_EXTERN NSString *const NSImageNameTouchBarRecordStopTemplate;
APPKIT_EXTERN NSString *const NSImageNameTouchBarSearchTemplate;
APPKIT_EXTERN NSString *const NSTouchBarItemIdentifierFlexibleSpace;
APPKIT_EXTERN NSString *const NSTouchBarItemIdentifierOtherItemsProxy;
#endif
#if !defined(__MAC_OS_X_VERSION_MAX_ALLOWED) || __MAC_OS_X_VERSION_MAX_ALLOWED < 101300
APPKIT_EXTERN NSString *const NSTextListMarkerDecimal;
APPKIT_EXTERN NSString *const NSTextListMarkerDisc;
#endif

#endif
