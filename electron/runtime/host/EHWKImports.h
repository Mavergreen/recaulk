// spec: electron/sdk/include -- WebKit's modern API with every class and constant a weak import, for core.dylib's EHWK*
//       files only: core.dylib links electron/sdk/WebKit.tbd with -weak_library. The loader never imports this, since a
//       weak link still loads WebKit with the binary, and the loader reads WebKit's version from its files first.
//       Where WebKit lacks a class, [TheClass class] is nil; test a constant's address before using it
#import <AppKit/AppKit.h>
// platform: 10.9's SDK has no WKWebView, so these say 10.10, and clang then imports them weakly for 10.9. weak_import
//           itself can't be given to a class this way. AppKit comes first, or its classes would be weak too
#pragma clang attribute push(__attribute__((availability(macos, introduced = 10.10))), \
                             apply_to = any(objc_interface, variable(is_global)))
#import <WebKit/WKBackForwardList.h>
#import <WebKit/WKBackForwardListItem.h>
#import <WebKit/WKContentWorld.h>
#import <WebKit/WKDownload.h>
#import <WebKit/WKDownloadDelegate.h>
#import <WebKit/WKFindConfiguration.h>
#import <WebKit/WKFindResult.h>
#import <WebKit/WKFoundation.h>
#import <WebKit/WKFrameInfo.h>
#import <WebKit/WKHTTPCookieStore.h>
#import <WebKit/WKNavigation.h>
#import <WebKit/WKNavigationAction.h>
#import <WebKit/WKNavigationDelegate.h>
#import <WebKit/WKNavigationResponse.h>
#import <WebKit/WKOpenPanelParameters.h>
#import <WebKit/WKPreferences.h>
#import <WebKit/WKScriptMessage.h>
#import <WebKit/WKScriptMessageHandler.h>
#import <WebKit/WKScriptMessageHandlerWithReply.h>
#import <WebKit/WKSecurityOrigin.h>
#import <WebKit/WKSnapshotConfiguration.h>
#import <WebKit/WKUIDelegate.h>
#import <WebKit/WKURLSchemeHandler.h>
#import <WebKit/WKURLSchemeTask.h>
#import <WebKit/WKUserContentController.h>
#import <WebKit/WKUserScript.h>
#import <WebKit/WKWebView.h>
#import <WebKit/WKWebViewConfiguration.h>
#import <WebKit/WKWebViewPrivate.h>
#import <WebKit/WKWebsiteDataRecord.h>
#import <WebKit/WKWebsiteDataStore.h>
#import <WebKit/WKWindowFeatures.h>
#pragma clang attribute pop
