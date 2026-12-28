#import <WebKit/WKFoundation.h>

@class WKWebView;
@protocol WKDownloadDelegate;

#pragma clang assume_nonnull begin
@interface WKDownload : NSObject<NSProgressReporting>
@property (nonatomic, readonly, nullable) NSURLRequest *originalRequest;
@property (nonatomic, readonly, weak) WKWebView *webView;
@property (nonatomic, weak) id <WKDownloadDelegate> delegate;
- (void)cancel:(void(^ _Nullable)(NSData * _Nullable resumeData))completionHandler;
@end
#pragma clang assume_nonnull end
