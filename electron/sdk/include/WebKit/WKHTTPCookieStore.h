#import <Foundation/Foundation.h>

@class WKHTTPCookieStore;

#pragma clang assume_nonnull begin
@protocol WKHTTPCookieStoreObserver <NSObject>
@optional
- (void)cookiesDidChangeInCookieStore:(WKHTTPCookieStore *)cookieStore;
@end

@interface WKHTTPCookieStore : NSObject
- (void)getAllCookies:(void (^)(NSArray *))completionHandler;       // NSHTTPCookie
- (void)setCookie:(NSHTTPCookie *)cookie completionHandler:(nullable void (^)(void))completionHandler;
- (void)deleteCookie:(NSHTTPCookie *)cookie completionHandler:(nullable void (^)(void))completionHandler;
- (void)addObserver:(id<WKHTTPCookieStoreObserver>)observer;
- (void)removeObserver:(id<WKHTTPCookieStoreObserver>)observer;
@end
#pragma clang assume_nonnull end
