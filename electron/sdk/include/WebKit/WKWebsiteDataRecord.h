#import <Foundation/Foundation.h>

#pragma clang assume_nonnull begin
extern NSString * const WKWebsiteDataTypeFetchCache;
extern NSString * const WKWebsiteDataTypeDiskCache;
extern NSString * const WKWebsiteDataTypeMemoryCache;
extern NSString * const WKWebsiteDataTypeCookies;
extern NSString * const WKWebsiteDataTypeLocalStorage;
extern NSString * const WKWebsiteDataTypeWebSQLDatabases;
extern NSString * const WKWebsiteDataTypeIndexedDBDatabases;
extern NSString * const WKWebsiteDataTypeServiceWorkerRegistrations;
extern NSString * const WKWebsiteDataTypeFileSystem;

@interface WKWebsiteDataRecord : NSObject
@property (nonatomic, readonly, copy) NSString *displayName;
@end
#pragma clang assume_nonnull end
